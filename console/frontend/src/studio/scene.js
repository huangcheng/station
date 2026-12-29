// Lazy-loaded by the signed-in console. The scene has no transport or API of
// its own. The operator controls and the 3D desk use the same React actions.
import * as THREE from "three"
import { OrbitControls } from "three/addons/controls/OrbitControls.js"
import { RoundedBoxGeometry } from "three/addons/geometries/RoundedBoxGeometry.js"
import { RoomEnvironment } from "three/addons/environments/RoomEnvironment.js"
import { RectAreaLightUniformsLib } from "three/addons/lights/RectAreaLightUniformsLib.js"
import { EffectComposer } from "three/addons/postprocessing/EffectComposer.js"
import { RenderPass } from "three/addons/postprocessing/RenderPass.js"
import { UnrealBloomPass } from "three/addons/postprocessing/UnrealBloomPass.js"
import { OutputPass } from "three/addons/postprocessing/OutputPass.js"

// Map sunrise, solar noon and sunset to 6, 12 and 18 on the lighting timeline.
// NOAA solar equations: https://gml.noaa.gov/grad/solcalc/solareqns.PDF
function lightingHour(now, location) {
  if (!location) return now.getHours() + now.getMinutes() / 60
  const year = now.getUTCFullYear(),
    start = Date.UTC(year, 0, 1)
  const gamma =
    (2 * Math.PI * (Math.floor(now / 60000) * 60000 - start - 43200000)) / (Date.UTC(year + 1, 0, 1) - start)
  const { cos, sin, PI } = Math
  const correction =
    229.18 *
    (0.000075 +
      0.001868 * cos(gamma) -
      0.032077 * sin(gamma) -
      0.014615 * cos(2 * gamma) -
      0.040849 * sin(2 * gamma))
  const declination =
    0.006918 -
    0.399912 * cos(gamma) +
    0.070257 * sin(gamma) -
    0.006758 * cos(2 * gamma) +
    0.000907 * sin(2 * gamma) -
    0.002697 * cos(3 * gamma) +
    0.00148 * sin(3 * gamma)
  const lat = (location.latitude * PI) / 180
  const angle = (cos((90.833 * PI) / 180) - sin(lat) * sin(declination)) / (cos(lat) * cos(declination))
  const minutes = now.getUTCHours() * 60 + now.getUTCMinutes() + correction + 4 * location.longitude
  const offset = ((minutes + 1440) % 1440) / 60 - 12
  if (angle >= 1) return 0 // Polar night
  if (angle <= -1) return 12 + 4 * sin((offset * PI) / 12) // Midnight sun
  const halfDay = (Math.acos(angle) * 12) / PI
  if (Math.abs(offset) <= halfDay) return 12 + (6 * offset) / halfDay
  const twilight = Math.min(1, (Math.abs(offset) - halfDay) / Math.min(1, 12 - halfDay))
  return offset < 0 ? 6 - twilight : 18 + twilight
}

export function createStudio(container, actions) {
  const scene = new THREE.Scene()
  // A softer focal plane beyond the glass. Preserve parallax on camera moves
  // and reuse the HDR view while only the room is animated.
  const exterior = new THREE.Scene()
  const vista = new THREE.WebGLRenderTarget(1, 1, { type: THREE.HalfFloatType })
  let vistaDirty = true
  scene.fog = new THREE.FogExp2("#b7b6a6", 0.006)
  const renderer = new THREE.WebGLRenderer({ powerPreference: "high-performance" })
  const gl = renderer.getContext()
  const info = gl.getExtension("WEBGL_debug_renderer_info")
  const software = info && /swiftshader|llvmpipe|software/i.test(gl.getParameter(info.UNMASKED_RENDERER_WEBGL))
  const maxScale = software ? 0.6 : Math.min(window.devicePixelRatio, 1.65)
  let renderScale = maxScale, frameCount = 0, frameMillis = 0
  renderer.setPixelRatio(renderScale)
  renderer.shadowMap.enabled = true
  // Refresh static room shadows only when the sun moves.
  renderer.shadowMap.autoUpdate = false
  renderer.shadowMap.type = THREE.PCFSoftShadowMap
  renderer.toneMapping = THREE.ACESFilmicToneMapping
  renderer.toneMappingExposure = 1.04
  renderer.outputColorSpace = THREE.SRGBColorSpace
  container.appendChild(renderer.domElement)
  const pmrem = new THREE.PMREMGenerator(renderer)
  const environmentScene = new RoomEnvironment()
  const environment = pmrem.fromScene(environmentScene, 0.05)
  scene.environment = environment.texture
  scene.environmentIntensity = 0.42
  environmentScene.dispose()
  pmrem.dispose()
  const camera = new THREE.PerspectiveCamera(43, 1, 0.1, 220)
  // The composer renders offscreen, so antialias its target directly.
  const target = new THREE.WebGLRenderTarget(1, 1, {
    type: THREE.HalfFloatType,
    samples: software ? 0 : Math.min(window.devicePixelRatio > 1.5 ? 2 : 4, renderer.capabilities.maxSamples),
  })
  const composer = new EffectComposer(renderer, target)
  composer.addPass(new RenderPass(scene, camera))
  const bloom = new UnrealBloomPass(new THREE.Vector2(800, 600), 0.22, 0.52, 1.05)
  bloom.enabled = !software
  composer.addPass(bloom)
  composer.addPass(new OutputPass())
  const controls = new OrbitControls(camera, renderer.domElement)
  controls.enableDamping = true
  controls.dampingFactor = 0.055
  controls.enablePan = false
  controls.rotateSpeed = 0.36
  controls.zoomSpeed = 0.55
  controls.minDistance = 5.8
  controls.maxDistance = 21
  controls.minPolarAngle = 0.95
  controls.maxPolarAngle = 1.48
  controls.minAzimuthAngle = -0.26
  controls.maxAzimuthAngle = 1.1
  const home = { position: new THREE.Vector3(4.65, 4.27, 8.16), target: new THREE.Vector3(0.66, 2.14, -0.84) }
  let paused = true,
    isPlaying = false,
    disposed = false,
    frameId = 0,
    cameraTween = null
  let previousTime = performance.now()
  const geometries = new Set(),
    materials = new Set(),
    textures = new Set()
  const material = (options, physical = false) => {
    const value = physical ? new THREE.MeshPhysicalMaterial(options) : new THREE.MeshStandardMaterial(options)
    materials.add(value)
    return value
  }
  const geometry = (value) => {
    geometries.add(value)
    return value
  }
  function canvasTexture(width, height, paint) {
    const canvas = document.createElement("canvas")
    canvas.width = width
    canvas.height = height
    paint(canvas.getContext("2d"), width, height)
    const texture = new THREE.CanvasTexture(canvas)
    texture.colorSpace = THREE.SRGBColorSpace
    texture.anisotropy = Math.min(renderer.capabilities.getMaxAnisotropy(), 8)
    textures.add(texture)
    return texture
  }
  let seed = 78123
  const random = () => {
    seed = (seed * 16807) % 2147483647
    return (seed - 1) / 2147483646
  }
  const wood = canvasTexture(512, 512, (ctx, w, h) => {
    ctx.fillStyle = "#715039"
    ctx.fillRect(0, 0, w, h)
    for (let i = 0; i < 1800; i++) {
      const light = random() > 0.5
      ctx.strokeStyle = light ? `rgba(192,149,97,${random() * 0.13})` : `rgba(31,21,18,${random() * 0.14})`
      ctx.lineWidth = random() * 1.8 + 0.3
      const x = random() * w
      ctx.beginPath()
      ctx.moveTo(x, 0)
      ctx.bezierCurveTo(x + random() * 14, h * 0.3, x - random() * 15, h * 0.7, x + random() * 7, h)
      ctx.stroke()
    }
  })
  wood.wrapS = wood.wrapT = THREE.RepeatWrapping
  const layoutSeed = seed
  const floorMap = canvasTexture(1024, 1024, (ctx, w, h) => {
    for (let x = 0; x < w; x += 64) {
      const offset = Math.floor((random() * h) / 2)
      for (let y = offset - h / 2; y < h; y += h / 2) {
        const start = Math.floor(random() * 384)
        ctx.drawImage(wood.image, start, 0, 128, 512, x, y, 64, h / 2)
        ctx.fillStyle = `rgba(35, 17, 10, ${random() * 0.3})`
        ctx.fillRect(x, y, 64, h / 2)
        ctx.strokeStyle = "#22120bc0"
        ctx.lineWidth = 1.8
        ctx.strokeRect(x, y, 64, h / 2)
        ctx.fillStyle = "#ffd19340"
        ctx.fillRect(x + 1, y, 1, h / 2)
      }
    }
  })
  floorMap.wrapS = floorMap.wrapT = THREE.RepeatWrapping
  floorMap.repeat.set(6, 6)
  const weave = canvasTexture(256, 256, (ctx, w, h) => {
    const cloth = ctx.createImageData(w, h)
    for (let i = 0; i < w * h; i++) {
      const thread = 186 + random() * 65 - (i % 3 === 0 ? 45 : 0)
      cloth.data.set([thread, thread, thread, 255], i * 4)
    }
    ctx.putImageData(cloth, 0, 0)
  })
  weave.wrapS = weave.wrapT = THREE.RepeatWrapping
  weave.repeat.set(3, 3)
  const rugMap = canvasTexture(1024, 1024, (ctx, w, h) => {
    ctx.fillStyle = "#b39b7c"
    ctx.fillRect(0, 0, w, h)
    for (const [offset, width, color] of [
      [5, 10, "#604539"],
      [17, 4, "#80593b"],
      [39, 32, "#484f4b"],
      [64, 7, "#784c37"],
      [78, 3, "#e0ceaa"],
    ]) {
      ctx.lineWidth = width
      ctx.strokeStyle = color
      ctx.strokeRect(offset, offset, w - offset * 2, h - offset * 2)
    }
    for (let edge = 0; edge < 4; edge++) {
      for (let x = 46; x < w - 40; x += 26) {
        ctx.save()
        ctx.translate(x, 39)
        ctx.rotate(Math.PI / 4)
        ctx.fillStyle = "#cbad7d"
        ctx.fillRect(-7, -7, 14, 14)
        ctx.fillStyle = "#79513c"
        ctx.fillRect(-4, -4, 8, 8)
        ctx.restore()
      }
      ctx.translate(w, 0)
      ctx.rotate(Math.PI / 2)
    }
    for (let i = 0; i < h; i++) {
      ctx.fillStyle = `rgba(57,31,19,${random() * 0.16})`
      ctx.fillRect(0, i, w, 1)
      ctx.fillStyle = `rgba(255,243,212,${random() * 0.12})`
      ctx.fillRect(i, 0, 1, h)
    }
  })
  seed = layoutSeed
  const glowMap = canvasTexture(128, 128, (ctx) => {
    const g = ctx.createRadialGradient(64, 64, 0, 64, 64, 64)
    g.addColorStop(0, "rgba(255,232,183,1)")
    g.addColorStop(0.15, "rgba(255,202,130,.65)")
    g.addColorStop(0.45, "rgba(255,182,108,.16)")
    g.addColorStop(1, "rgba(255,176,99,0)")
    ctx.fillStyle = g
    ctx.fillRect(0, 0, 128, 128)
  })
  const shadowMap = canvasTexture(128, 128, (ctx) => {
    const g = ctx.createRadialGradient(64, 64, 4, 64, 64, 64)
    g.addColorStop(0, "rgba(0,0,0,.93)")
    g.addColorStop(0.5, "rgba(0,0,0,.37)")
    g.addColorStop(1, "rgba(0,0,0,0)")
    ctx.fillStyle = g
    ctx.fillRect(0, 0, 128, 128)
  })
  // Capture the actual glazing, lamps and skyline in the desk finish.
  const reflection = new THREE.WebGLCubeRenderTarget(128, { type: THREE.HalfFloatType })
  const probe = new THREE.CubeCamera(0.1, 180, reflection)
  const mats = {
    plaster: material({ color: "#1d3741", roughness: 0.94 }),
    plasterDark: material({ color: "#152931", roughness: 0.88 }),
    wood: material({ map: wood, color: "#b59b7e", roughness: 0.42 }),
    floor: material({ map: floorMap, color: "#d5ae94", roughness: 0.57, bumpMap: floorMap, bumpScale: 0.12 }),
    lacquer: material(
      { color: "#0b1012", roughness: 0.145, metalness: 0.23, clearcoat: 1, clearcoatRoughness: 0.068 },
      true,
    ),
    lacquerEdge: material({ color: "#0d1214", roughness: 0.14, metalness: 0.22 }),
    brass: material({ color: "#b89b63", metalness: 0.78, roughness: 0.28 }),
    bronze: material({ color: "#3c4135", metalness: 0.7, roughness: 0.4 }),
    ivory: material({ color: "#e6dfcb", roughness: 0.52 }),
    fabric: material(
      {
        color: "#486960",
        map: weave,
        bumpMap: weave,
        bumpScale: 0.022,
        roughness: 0.88,
        sheen: 0.5,
        sheenColor: "#9ba994",
      },
      true,
    ),
    linen: material({ color: "#b9aa88", roughness: 1, side: THREE.DoubleSide }),
    rug: material({ map: rugMap, roughness: 1, bumpMap: rugMap, bumpScale: 0.08 }),
    dark: material({ color: "#111b1b", roughness: 0.62 }),
    leaf: material({ color: "#405943", roughness: 0.85, side: THREE.DoubleSide }),
    pot: material({ color: "#736753", roughness: 0.9 }),
  }
  function mesh(geo, mat, parent = scene, position = [0, 0, 0]) {
    const object = new THREE.Mesh(geometry(geo), mat)
    object.position.set(...position)
    object.castShadow = true
    object.receiveShadow = true
    parent.add(object)
    return object
  }
  const box = (w, h, d, mat, parent, p) => mesh(new THREE.BoxGeometry(w, h, d), mat, parent, p)
  const padded = (w, h, d, radius, mat, parent, p) =>
    mesh(new RoundedBoxGeometry(w, h, d, 3, radius), mat, parent, p)
  const cylinder = (rt, rb, h, mat, parent, p, segments = 32) =>
    mesh(new THREE.CylinderGeometry(rt, rb, h, segments), mat, parent, p)
  function rod(a, b, radius, mat, parent = scene) {
    const start = new THREE.Vector3(...a),
      end = new THREE.Vector3(...b),
      delta = end.clone().sub(start)
    const object = cylinder(
      radius,
      radius,
      delta.length(),
      mat,
      parent,
      start.clone().add(end).multiplyScalar(0.5).toArray(),
      10,
    )
    object.quaternion.setFromUnitVectors(new THREE.Vector3(0, 1, 0), delta.normalize())
    return object
  }
  function contactShadow(x, z, width, depth, opacity = 0.5, parent = scene, y = 0.017) {
    const mat = new THREE.MeshBasicMaterial({ map: shadowMap, transparent: true, opacity, depthWrite: false })
    materials.add(mat)
    const object = mesh(new THREE.PlaneGeometry(width, depth), mat, parent, [x, y, z])
    object.rotation.x = -Math.PI / 2
    object.castShadow = false
  }

  // Soft occlusion behind the wall-mounted equipment and along the skirting.
  function wallShadow(x, y, w, h, side = false) {
    const mat = new THREE.MeshBasicMaterial({
      map: shadowMap,
      transparent: true,
      opacity: 0.82,
      depthWrite: false,
    })
    materials.add(mat)
    const panel = mesh(new THREE.PlaneGeometry(w, h), mat, scene, side ? [-8.993, y, x] : [x, y, -6.002])
    if (side) panel.rotation.y = Math.PI / 2
    panel.castShadow = false
  }
  wallShadow(-6.05, 1.15, 6.2, 4.9)
  wallShadow(-6, 3.06, 5.3, 0.77)
  wallShadow(-6, 4.45, 5.3, 0.82)
  wallShadow(-1.5, 4.52, 5.4, 4.75, true)
  wallShadow(0.7, 0.22, 10, 1.47, true)
  contactShadow(-5.8, -5.63, 7.2, 3.05, 0.88)
  contactShadow(-8.85, 0.22, 1.35, 14, 0.88)

  // Architectural shell: an elevated room open to the evening skyline.
  box(32, 0.25, 30, mats.floor, scene, [6.8, -0.15, 8.75])
  box(5.65, 7.5, 0.28, mats.plaster, scene, [-6.2, 3.65, -6.15])
  box(0.3, 7.5, 30, mats.plaster, scene, [-9.15, 3.65, 8.75])
  box(18.5, 0.22, 0.3, mats.plasterDark, scene, [0, 7.3, -6.1])
  box(0.3, 0.22, 13, mats.plasterDark, scene, [-9.1, 7.3, 0.1])
  box(32, 0.18, 30, mats.plasterDark, scene, [6.8, 7.38, 8.75])
  box(32, 0.22, 0.12, mats.wood, scene, [6.8, 0.11, -5.99])
  box(0.12, 0.22, 30, mats.wood, scene, [-8.98, 0.11, 8.75])
  // Bronze mullions and clear glazing leave the skyline visible.
  ;[-3.36, 0.62, 4.62, 8.95, 13, 17, 21].forEach((x) =>
    box(0.095, 7.25, 0.17, mats.bronze, scene, [x, 3.58, -6.02]),
  )
  box(26, 0.09, 0.16, mats.bronze, scene, [9.6, 6.75, -6.02])
  box(26, 0.12, 0.22, mats.bronze, scene, [9.6, 0.22, -6.02])
  const glass = material({
    color: "#b8ceca",
    transparent: true,
    opacity: 0.035,
    roughness: 0.08,
    metalness: 0.1,
    depthWrite: false,
  })
  box(26, 6.9, 0.025, glass, scene, [9.6, 3.55, -6.1]).castShadow = false
  const velvet = material(
    {
      color: "#584034",
      roughness: 0.91,
      bumpMap: weave,
      bumpScale: 0.04,
      side: THREE.DoubleSide,
      sheen: 0.48,
      sheenColor: "#d3a67b",
    },
    true,
  )
  const voile = material({
    color: "#ffe1bc",
    emissive: "#663d26",
    roughness: 1,
    side: THREE.DoubleSide,
    transparent: true,
    opacity: 0.58,
  })
  function curtain(edge, side) {
    for (const sheer of [true, false]) {
      const geo = new THREE.PlaneGeometry(1, 7.18, 78, 54)
      const pos = geo.attributes.position
      for (let i = 0; i < pos.count; i++) {
        const u = pos.getX(i) + 0.5,
          y = pos.getY(i) + 3.59
        const flare = Math.pow(Math.abs(y - 2.62) / 4.56, 0.83)
        const width = sheer ? 1.12 : 0.49 + 1.48 * flare
        const fold = Math.cos(u * Math.PI * 12 + 0.15 * Math.sin(y * 2))
        pos.setXYZ(i, side * u * width, y + 0.04, fold * width * 0.073 + 0.09 * flare)
      }
      geo.computeVertexNormals()
      const panel = mesh(geo, sheer ? voile : velvet, scene, [edge, 0, sheer ? -5.82 : -5.54])
      panel.castShadow = !sheer
    }
    const band = cylinder(0.35, 0.35, 0.2, mats.brass, scene, [edge + side * 0.25, 2.62, -5.54])
    band.scale.z = 0.46
  }
  curtain(-3.33, 1)
  curtain(8.96, -1)
  rod([-3.4, 7.21, -5.52], [8.95, 7.21, -5.52], 0.035, mats.brass)

  // Keep the sun and the thin bands of cloud at optical infinity as the camera orbits.
  const daylight = { value: 1 }
  const horizon = { value: new THREE.Color() }
  const zenith = { value: new THREE.Color() }
  const sunRay = { value: new THREE.Vector3() }
  const sky = mesh(
    new THREE.SphereGeometry(150, 48, 32),
    new THREE.ShaderMaterial({
      side: THREE.BackSide,
      depthWrite: false,
      uniforms: { daylight, horizon, zenith, sunRay },
      vertexShader: `
      varying vec3 direction;
      void main() {
        direction = position;
        gl_Position = projectionMatrix * viewMatrix * vec4(cameraPosition + position, 1.);
      }`,
      fragmentShader: `
      varying vec3 direction;
      uniform float daylight;
      uniform vec3 horizon, zenith, sunRay;
      float hash(vec2 p) {
        vec3 q = fract(p.xyx * vec3(.1031, .1030, .0973));
        q += dot(q, q.yzx + 33.33);
        return fract((q.x + q.y) * q.z);
      }
      float noise(vec2 p) {
        vec2 i = floor(p), f = smoothstep(0., 1., fract(p));
        return mix(mix(hash(i), hash(i + vec2(1,0)), f.x),
                   mix(hash(i + vec2(0,1)), hash(i + 1.), f.x), f.y);
      }
      void main() {
        vec3 ray = normalize(direction);
        float d = distance(ray, normalize(sunRay));
        vec3 sky = mix(horizon, zenith, smoothstep(-.015,.195,ray.y));
        vec2 p = ray.xy * vec2(12., 95.) + 15.;
        float wisps = noise(p) * .55 + noise(p * 2.3) * .3 + noise(p * 5.) * .15;
        sky = mix(sky, horizon * 1.24, .46 * smoothstep(.5,.79,wisps));
        sky += daylight * (horizon * exp(-d * 12.) + vec3(1.,.6,.32) * exp(-d * 30.));
        sky += daylight * vec3(9.,7.,3.) * (1. - smoothstep(.023,.025,d));
        vec2 stars = ray.xy * 100.;
        sky += (1. - daylight) * step(.986, hash(floor(stars))) * (1. - smoothstep(.0,.16,length(fract(stars) - .5)));
        gl_FragColor = vec4(sky, 1.);
      }`,
    }),
    exterior,
  )
  sky.castShadow = false
  materials.add(sky.material)

  // Use world-space facade coordinates so the storeys match across scaled instances.
  const cityMat = new THREE.ShaderMaterial({
    uniforms: { daylight, horizon },
    vertexShader: `
      varying vec3 world;
      varying vec3 face;
      varying vec2 facade;
      void main() {
        world = (instanceMatrix * vec4(position, 1.)).xyz;
        face = normal;
        vec3 origin = instanceMatrix[3].xyz;
        facade.x = fract(sin(dot(origin.xz, vec2(3.7, 2.1))) * 421.7);
        facade.y = origin.y + .5 * instanceMatrix[1].y;
        gl_Position = projectionMatrix * viewMatrix * vec4(world, 1.);
      }`,
    fragmentShader: `
      varying vec3 world;
      varying vec3 face;
      varying vec2 facade;
      uniform float daylight;
      uniform vec3 horizon;
      void main() {
        float style = facade.x;
        float belowRoof = facade.y - world.y;
        vec2 pitch = vec2(mix(2.2, 5.6, style), mix(1.62, 2.32, style));
        vec2 uv = vec2(world.x + world.z, belowRoof) * pitch;
        vec2 cell = floor(uv);
        float light = fract(sin(dot(cell, vec2(13.47, 71.41))) * 4375.5);
        vec2 pane = abs(fract(uv) - .5);
        float windowMask = (1. - smoothstep(.25,.34,pane.x)) * (1. - smoothstep(.21,.32,pane.y));
        // Recessed bands of glass, masonry piers and a parapet at the roof.
        float band = 1. - smoothstep(.24, .4, pane.y);
        if (style < .34) windowMask = band * (1. - smoothstep(.43, .5, pane.x));
        if (style > .74) windowMask = (1. - smoothstep(.25,.38,pane.x)) * (1. - smoothstep(.34,.46,pane.y));
        windowMask *= smoothstep(.12,.23,belowRoof);
        float side = abs(face.x);
        vec3 wall = mix(vec3(.059,.078,.126), vec3(.27,.145,.116), side);
        wall *= mix(vec3(.07,.10,.17), vec3(1.), daylight);
        wall *= .62 + .84 * fract(style * 5.13);
        wall *= 1. - .34 * smoothstep(.42,.5,pane.y);
        wall += horizon * daylight * .15 * (1. - smoothstep(.015,.08,belowRoof));
        vec3 lamp = mix(vec3(1.4,.57,.15), vec3(.58,.72,.93), step(.94,light));
        float lit = smoothstep(.74, .98, light) * (1. - daylight);
        float reflected = smoothstep(-6., 9., world.y) * (.75 + .25 * sin(cell.x * .74));
        vec3 glazing = style < .34 ? mix(wall, horizon, .29 * reflected) : wall * (.18 + light * .4);
        vec3 glass = mix(glazing, lamp, lit);
        vec3 col = mix(wall, glass, windowMask);
        col = mix(col, horizon * .23 * (.06 + daylight), abs(face.y));
        col += horizon * .038 * smoothstep(3., 12., -world.y);
        float haze = smoothstep(29., 88., distance(cameraPosition, world) - world.y * .85);
        float scatter = .08 + haze * .76;
        gl_FragColor = vec4(mix(col, horizon * .82, scatter),1.);
      }`,
  })
  materials.add(cityMat)
  const buildings = new THREE.InstancedMesh(geometry(new THREE.BoxGeometry()), cityMat, 600)
  const dummy = new THREE.Object3D()
  let count = 0
  function block(x, base, z, w, h, d) {
    dummy.position.set(x, base + h / 2, z)
    dummy.scale.set(w, h, d)
    dummy.updateMatrix()
    buildings.setMatrixAt(count++, dummy.matrix)
  }
  for (let row = 0; row < 6; row++) {
    for (let i = 0; i < 24; i++) {
      const x = (i - 12) * 4.6 + random() * 1.2
      const z = -20 - row * 8 - random() * 3
      const w = 1.6 + random() * 3,
        d = 2 + random() * 2
      const roof = -9 + row * 1.35 + random() * 10
      block(x, -14, z, w, roof + 14, d)
      if (random() < 0.65) block(x, roof, z, w * 0.56, 0.25 + random() * 0.7, d * 0.55)
      if (i % 3 === 0) {
        block(x + w * 0.37, roof, z, 0.075, 1.25, 0.075)
        block(x + w * 0.37, roof + 1.25, z, 0.028, 0.74, 0.028)
      }
      if (i % 4 === 1) block(x, roof, z, w * 0.72, 1.7, d * 0.85)
    }
  }
  for (const [x, z, h] of [
    [-5, -55, 10],
    [15, -63, 12],
    [-28, -65, 11],
  ]) {
    block(x, -14, z, 1.9, h + 14, 2)
    block(x, h, z, 1.2, 0.8, 1.3)
    block(x, h + 0.8, z, 0.06, 2, 0.06)
  }
  buildings.count = count
  exterior.add(buildings)

  // Sample a small circular aperture at the far depth plane. The room keeps
  // its sharp edges, including the mullions in front of distant lights.
  const aperture = new THREE.ShaderMaterial({
    uniforms: { city: { value: vista.texture }, stepUV: { value: new THREE.Vector2() } },
    depthWrite: false,
    vertexShader: `
      varying vec2 screenUV;
      void main() {
        screenUV = uv;
        gl_Position = vec4(position.xy, 1., 1.);
      }`,
    fragmentShader: `
      uniform sampler2D city;
      uniform vec2 stepUV;
      varying vec2 screenUV;
      void main() {
        vec3 sum = texture2D(city, screenUV).rgb;
        for (int i = 0; i < 12; i++) {
          float angle = float(i) * 2.39996;
          vec2 tap = vec2(cos(angle), sin(angle)) * sqrt((float(i) + .5) / 12.);
          sum += texture2D(city, screenUV + tap * stepUV).rgb;
        }
        gl_FragColor = vec4(sum / 13., 1.);
      }`,
  })
  materials.add(aperture)
  const windowView = mesh(new THREE.PlaneGeometry(2, 2), aperture)
  windowView.frustumCulled = windowView.castShadow = false
  windowView.renderOrder = 1

  RectAreaLightUniformsLib.init()
  const hemi = new THREE.HemisphereLight("#d7e6e1", "#544433", 0.95)
  scene.add(hemi)
  const sunlight = new THREE.DirectionalLight("#ffae62", 5.4)
  sunlight.position.set(-2.4, 5.6, -12)
  sunlight.target.position.set(2, 0, 3)
  sunlight.castShadow = true
  sunlight.shadow.mapSize.setScalar(software ? 512 : 2048)
  Object.assign(sunlight.shadow.camera, { left: -13, right: 13, top: 13, bottom: -13, near: 1, far: 42 })
  sunlight.shadow.bias = -0.0003
  sunlight.shadow.normalBias = 0.025
  sunlight.shadow.radius = 4
  scene.add(sunlight, sunlight.target)
  const windowFill = new THREE.RectAreaLight("#ffae6e", 4.5, 9, 5)
  windowFill.position.set(2, 4.2, -5.8)
  windowFill.lookAt(1, 1, 2)
  scene.add(windowFill)
  const interiorFill = new THREE.PointLight("#f2c58e", 12, 11, 2)
  interiorFill.position.set(-6, 4.3, -3.4)
  scene.add(interiorFill)
  // Broad reflected light on the player side keeps the glossy case legible.
  const bounce = new THREE.RectAreaLight("#ffe0b7", 1.8, 4.6, 1.45)
  bounce.position.set(0.1, 3.9, 5.2)
  bounce.lookAt(2.3, 1.4, 0.8)
  scene.add(bounce)
  const deskLight = new THREE.SpotLight("#f6dfb7", 24, 17, Math.PI / 4, 0.7, 2)
  deskLight.position.set(1, 6.6, 2)
  deskLight.target.position.set(2.3, 1.5, -0.5)
  scene.add(deskLight, deskLight.target)

  // The desk faces the operator. Coordinates below are relative to its top.
  const desk = new THREE.Group()
  desk.position.set(1.77, 1.58, -0.18)
  desk.rotation.y = 0.135
  scene.add(desk)
  const graphite = material({ color: "#32363a", metalness: 0.46, roughness: 0.36 })
  const nickel = material({ color: "#b1ac9f", roughness: 0.28, metalness: 0.7 })
  const rubber = material({ color: "#141518", roughness: 0.83 })
  const deskFinish = material({
    map: wood,
    color: "#d5ab89",
    roughness: 0.37,
    envMap: software ? null : reflection.texture,
    envMapIntensity: 0.48,
  })
  probe.position.set(1.77, 2.18, -0.18)
  function reflectRoom() {
    if (software) return
    desk.visible = windowView.visible = false
    scene.add(sky, buildings)
    probe.update(renderer, scene)
    exterior.add(sky, buildings)
    desk.visible = windowView.visible = true
  }
  function lightPaint(color, intensity) {
    return material({ color: "#141414", emissive: color, emissiveIntensity: intensity })
  }
  const amber = lightPaint("#ff9527", 2.7)
  const green = lightPaint("#6bffb4", 1.4)
  const coral = lightPaint("#ff2820", 3.8)
  function display(texture, width, height, parent, pos, intensity = 1) {
    const surface = lightPaint("#ffffff", intensity)
    surface.emissiveMap = texture
    const screen = mesh(new THREE.PlaneGeometry(width, height), surface, parent, pos)
    screen.castShadow = screen.receiveShadow = false
    return screen
  }
  function cable(points, radius, mat, parent) {
    const curve = new THREE.CatmullRomCurve3(points.map((p) => new THREE.Vector3(...p)))
    return mesh(new THREE.TubeGeometry(curve, 48, radius, 8, false), mat, parent)
  }
  padded(6.72, 0.22, 3.24, 0.085, deskFinish, desk, [0, -0.11, 0])
  padded(6.51, 0.09, 3.08, 0.03, graphite, desk, [0, -0.251, 0])
  box(6.46, 0.013, 0.016, amber, desk, [0, -0.24, 1.547])
  for (const x of [-2.67, 2.67]) {
    padded(0.77, 1.3, 2.42, 0.055, mats.wood, desk, [x, -0.93, 0])
    box(0.64, 1.12, 0.05, graphite, desk, [x, -0.91, 1.221])
    for (let i = 0; i < 5; i++) {
      box(0.55, 0.15, 0.035, rubber, desk, [x, -0.55 - i * 0.19, 1.259])
      box(0.055, 0.018, 0.015, i % 2 ? green : amber, desk, [x + 0.17, -0.55 - i * 0.19, 1.281])
    }
    contactShadow(x, 0, 1.9, 3.7, 0.9, desk, -1.565)
  }
  contactShadow(1.77, -0.18, 8.6, 5.2, 0.85)

  // Sloped twelve-channel desk. Shared geometry keeps the controls inexpensive.
  const mixer = new THREE.Group()
  mixer.position.set(0.25, 0.236, 0.44)
  mixer.rotation.x = 0.136
  desk.add(mixer)
  padded(3.87, 0.174, 1.92, 0.043, graphite, mixer, [0, -0.087, 0])
  for (const x of [-1.96, 1.96]) padded(0.104, 0.244, 2.01, 0.032, deskFinish, mixer, [x, -0.083, 0])
  padded(3.83, 0.113, 0.148, 0.048, rubber, mixer, [0, -0.015, 1.004])
  const faceMap = canvasTexture(1536, 768, (ctx, w, h) => {
    ctx.fillStyle = "#303137"
    ctx.fillRect(0, 0, w, h)
    ctx.textAlign = "center"
    ctx.font = "bold 15px Helvetica"
    for (let i = 0; i < 12; i++) {
      const x = i * 128 + 64
      ctx.fillStyle = "#18191c"
      ctx.fillRect(x - 64, 0, 2, h)
      ctx.fillStyle = "#cbc3ad"
      ctx.fillText(
        ["MIC 1", "MIC 2", "LINE", "AUX", "DECK A", "DECK B", "CART", "BEDS", "CUE", "RETURN", "PGM", "MAIN"][i],
        x,
        34,
      )
      ctx.fillRect(x - 45, 298, 90, 2)
      for (let j = 0; j < 28; j++) {
        const len = j % 3 ? 10 : 20
        ctx.fillRect(x - 15 - len, 346 + j * 11, len, 2)
        ctx.fillRect(x + 15, 346 + j * 11, len, 2)
      }
      ctx.fillStyle = "#0b0c0d"
      ctx.fillRect(x - 5, 337, 10, 316)
    }
  })
  const panel = mesh(
    new THREE.PlaneGeometry(3.84, 1.92),
    material({ map: faceMap, roughness: 0.64 }),
    mixer,
    [0, 0.003, 0],
  )
  panel.rotation.x = -Math.PI / 2

  function batch(geo, mat, count) {
    const group = new THREE.InstancedMesh(geometry(geo), mat, count)
    group.castShadow = group.receiveShadow = true
    mixer.add(group)

    return group
  }
  const knobs = batch(new THREE.CylinderGeometry(0.064, 0.073, 0.092, 20), graphite, 36)
  const caps = batch(new THREE.CylinderGeometry(0.054, 0.054, 0.011, 20), mats.ivory, 36)
  const faders = batch(new RoundedBoxGeometry(0.176, 0.063, 0.11, 2, 0.016), mats.ivory, 12)
  const marks = batch(new THREE.BoxGeometry(0.163, 0.004, 0.014), rubber, 12)
  const buttonColors = [coral, amber, green]
  for (let i = 0; i < 12; i++) {
    const x = (i - 5.5) * 0.32
    for (let j = 0; j < 3; j++) {
      const z = -0.75 + j * 0.227
      knobs.setMatrixAt(i * 3 + j, new THREE.Matrix4().makeTranslation(x, 0.051, z))
      caps.setMatrixAt(i * 3 + j, new THREE.Matrix4().makeTranslation(x, 0.099, z))
      caps.setColorAt(i * 3 + j, new THREE.Color(["#e17b46", "#70969e", "#e5d4b3"][j]))
    }
    const z = 0.18 + 0.36 * (0.5 + 0.5 * Math.sin(i * 4.34))
    faders.setMatrixAt(i, new THREE.Matrix4().makeTranslation(x, 0.041, z))
    faders.setColorAt(i, new THREE.Color(i < 10 ? "#fff6e4" : "#fb4632"))
    marks.setMatrixAt(i, new THREE.Matrix4().makeTranslation(x, 0.074, z))
    for (const side of [-1, 1]) {
      const lit = side === 1 || i % 3 === 1
      padded(0.105, 0.039, 0.102, 0.012, lit ? buttonColors[(i + side + 1) % 3] : rubber, mixer, [
        x + side * 0.068,
        0.028,
        0.815,
      ])
    }
  }

  // Twin illuminated analogue VU meters and an operator clock.
  const bridge = new THREE.Group()
  bridge.position.set(0.25, 0.52, -0.661)
  bridge.rotation.x = -0.235
  desk.add(bridge)
  padded(3.96, 0.623, 0.47, 0.054, rubber, bridge, [0, 0, 0])
  padded(3.84, 0.551, 0.046, 0.018, graphite, bridge, [0, 0, 0.238])
  const scale = canvasTexture(512, 208, (ctx, w, h) => {
    const g = ctx.createLinearGradient(0, 0, 0, h)
    g.addColorStop(0, "#ffac44")
    g.addColorStop(0.7, "#ffe0a3")
    g.addColorStop(1, "#b76225")
    ctx.fillStyle = g
    ctx.fillRect(0, 0, w, h)
    ctx.translate(256, 207)
    ctx.lineWidth = 5
    for (let i = -12; i <= 12; i++) {
      const a = i * 0.046
      ctx.strokeStyle = i >= 6 ? "#bd2315" : "#2c1d11"
      ctx.beginPath()
      ctx.moveTo(Math.sin(a) * 338, -Math.cos(a) * 134)
      ctx.lineTo(Math.sin(a) * 370, -Math.cos(a) * (i % 3 ? 148 : 163))
      ctx.stroke()
    }
    ctx.fillStyle = "#2b1c10"
    ctx.textAlign = "center"
    ctx.font = "bold 27px Helvetica"
    ctx.fillText("VU", 0, -53)
  })
  const needles = []
  for (const x of [-1.35, -0.25]) {
    padded(1.043, 0.48, 0.066, 0.026, rubber, bridge, [x, 0, 0.274])
    display(scale, 0.946, 0.392, bridge, [x, 0, 0.31], 0.98)
    const pivot = new THREE.Group()
    pivot.position.set(x, -0.185, 0.318)
    bridge.add(pivot)
    box(0.011, 0.314, 0.007, rubber, pivot, [0, 0.157, 0])
    pivot.rotation.z = 0.89
    needles.push(pivot)
  }
  const clockFace = canvasTexture(576, 176, () => {})
  display(clockFace, 1.29, 0.394, bridge, [1.07, 0, 0.27], 1.7)
  function updateClock() {
    const ctx = clockFace.image.getContext("2d")
    ctx.fillStyle = "#0a0c0e"
    ctx.fillRect(0, 0, 576, 176)
    ctx.fillStyle = "#ff633b"
    ctx.textAlign = "center"
    ctx.font = "bold 94px monospace"
    ctx.fillText(new Date().toTimeString().slice(0, 8), 288, 110)
    ctx.fillStyle = "#bea98b"
    ctx.font = "20px monospace"
    ctx.fillText("S T A T I O N    /    LOCAL TIME", 288, 151)
    clockFace.needsUpdate = true
  }
  updateClock()

  // Red tally box on the meter bridge, mirrored by the light on the boom.
  const signMap = canvasTexture(640, 160, () => {})
  function paintTally(onAir) {
    const { width: w, height: h } = signMap.image
    const ctx = signMap.image.getContext("2d")
    ctx.fillStyle = onAir ? "#bc0805" : "#37251b"
    ctx.fillRect(0, 0, w, h)
    ctx.strokeStyle = "#ff6147"
    ctx.lineWidth = 5
    ctx.strokeRect(9, 9, w - 18, h - 18)
    ctx.fillStyle = "#fff6e8"
    ctx.textAlign = "center"
    ctx.font = onAir ? "bold 116px Helvetica" : "bold 99px Helvetica"
    ctx.fillText(onAir ? "ON AIR" : "STANDBY", 320, 122)
    signMap.needsUpdate = true
  }
  padded(1.66, 0.467, 0.322, 0.04, rubber, desk, [-0.585, 1.086, -0.69])
  const sign = display(signMap, 1.551, 0.388, desk, [-0.585, 1.086, -0.523], 2.9)
  const spill = new THREE.PointLight("#ff2a12", 1.9, 2.45)
  spill.position.set(-0.585, 1.06, -0.365)
  desk.add(spill)

  // Studio display. The map is decorative. Only show data returned by the station.
  const monitor = new THREE.Group()
  monitor.position.set(-2.293, 1.254, -0.59)
  monitor.rotation.set(-0.115, 0.52, 0, "YXZ")
  desk.add(monitor)
  padded(2.04, 1.293, 0.118, 0.048, rubber, monitor, [0, 0, 0])
  rod([-2.29, 0, -0.68], [-2.29, 1.04, -0.68], 0.067, graphite, desk)
  padded(0.815, 0.057, 0.49, 0.024, graphite, desk, [-2.29, 0.031, -0.68])
  const network = canvasTexture(960, 576, () => {})
  const mapScreen = display(network, 1.934, 1.161, monitor, [0, 0, 0.065], 1.38)
  function drawNetwork(channel) {
    const ctx = network.image.getContext("2d")

    ctx.fillStyle = "#09191d"
    ctx.fillRect(0, 0, 960, 576)
    ctx.fillStyle = "#e6c58a"
    ctx.font = "bold 27px monospace"
    ctx.fillText("STATION  /  INTERNET RADIO", 42, 53)
    ctx.fillStyle = "#85c7bf"
    ctx.textAlign = "right"
    ctx.fillText(channel?.listeners != null ? channel.listeners + " LISTENING" : "—", 913, 53)
    ctx.textAlign = "left"
    // Stylised land outlines in a small dotted projection.
    const shapes = [
      [
        [66, 133],
        [125, 102],
        [233, 93],
        [326, 143],
        [269, 174],
        [241, 226],
        [204, 227],
        [240, 266],
        [189, 238],
        [159, 183],
        [109, 159],
      ],
      [
        [226, 260],
        [293, 271],
        [338, 303],
        [306, 352],
        [268, 415],
        [247, 373],
        [240, 322],
        [214, 288],
      ],
      [
        [382, 228],
        [416, 191],
        [488, 204],
        [531, 264],
        [487, 354],
        [447, 368],
        [435, 301],
        [388, 286],
      ],
      [
        [393, 179],
        [457, 108],
        [536, 137],
        [674, 92],
        [847, 128],
        [767, 174],
        [736, 230],
        [691, 249],
        [719, 292],
        [655, 260],
        [624, 219],
        [593, 271],
        [554, 214],
        [512, 230],
        [477, 179],
      ],
      [
        [717, 332],
        [789, 305],
        [827, 359],
        [773, 372],
        [750, 350],
        [710, 364],
      ],
    ]
    ctx.fillStyle = "#417374"
    for (const points of shapes) {
      ctx.beginPath()
      for (const [x, y] of points) ctx.lineTo(x, y)
      ctx.closePath()
      for (let y = 90; y < 420; y += 10)
        for (let x = 60; x < 880; x += 10) if (ctx.isPointInPath(x, y)) ctx.fillRect(x, y, 6, 6)
    }
    ctx.fillStyle = "#17383b"
    ctx.fillRect(0, 439, 960, 137)
    ctx.fillStyle = "#fbefd9"
    ctx.font = "bold 44px Helvetica"
    ctx.fillText(channel?.now?.title || channel?.name || "No signal", 40, 500, 880)
    ctx.fillStyle = "#a3ccc0"
    ctx.font = "24px monospace"
    ctx.fillText(channel ? channel.mount + "  ·  " + channel.status.toUpperCase() : "", 42, 547, 880)
    network.needsUpdate = true
  }
  // Articulated twin-rail boom with a suspended dynamic microphone.
  const A = [2.91, 0.42, -1.19],
    B = [2.61, 2.62, -1.12],
    C = [1.077, 2.26, 0.05]
  cylinder(0.162, 0.204, 0.13, graphite, desk, [A[0], 0.065, A[2]])
  cylinder(0.063, 0.067, 0.43, nickel, desk, [A[0], 0.239, A[2]])
  for (const [from, to] of [
    [A, B],
    [B, C],
  ]) {
    for (const offset of [-0.066, 0.066]) {
      const shift = ([x, y, z]) => [x + offset, y + offset, z]
      rod(shift(from), shift(to), 0.032, graphite, desk)
    }
  }
  for (const pt of [A, B, C]) {
    cylinder(0.117, 0.117, 0.17, rubber, desk, pt).rotation.x = Math.PI / 2
    cylinder(0.05, 0.05, 0.183, nickel, desk, pt).rotation.x = Math.PI / 2
  }
  cable(
    [
      A,
      [3.07, 1, -1.13],
      [2.79, 2.4, -1.09],
      [2.61, 2.71, -1.12],
      [1.97, 2.46, -0.67],
      C,
      [0.93, 2.16, 0.08],
      [1.113, 1.86, 0.18],
    ],
    0.016,
    rubber,
    desk,
  )
  const mic = new THREE.Group()
  mic.position.set(1.065, 1.84, 0.197)
  mic.rotation.set(-0.34, 0.21, -0.7)
  desk.add(mic)
  rod(C, [1.065, 1.84, 0.197], 0.05, graphite, desk)
  cylinder(0.167, 0.171, 0.42, graphite, mic, [0, -0.14, 0])
  const grilleTexture = canvasTexture(512, 256, (ctx, w, h) => {
    ctx.fillStyle = "#504e4d"
    ctx.fillRect(0, 0, w, h)
    ctx.fillStyle = "#060606"
    for (let y = 0; y < h; y += 8) for (let x = 0; x < w; x += 8) ctx.fillRect(x + (y % 16) / 2, y, 6, 6)
  })
  const meshCover = material({ map: grilleTexture, bumpMap: grilleTexture, bumpScale: 0.046, roughness: 0.71 })
  mesh(new THREE.CapsuleGeometry(0.182, 0.242, 10, 36), meshCover, mic, [0, -0.437, 0])
  cylinder(0.182, 0.183, 0.046, coral, mic, [0, -0.262, 0])
  for (const y of [-0.3, -0.218, 0.046]) cylinder(0.19, 0.19, 0.026, nickel, mic, [0, y, 0])
  cylinder(0.049, 0.056, 0.453, graphite, mic, [0, -0.057, 0]).rotation.x = Math.PI / 2
  cylinder(0.069, 0.069, 0.024, nickel, mic, [0, -0.057, 0.239]).rotation.x = Math.PI / 2
  // Over-ear headphones resting on a turned metal stand.
  const cans = new THREE.Group()
  cans.position.set(2.793, 0, 0.574)
  cans.rotation.y = -0.48
  desk.add(cans)
  cylinder(0.285, 0.305, 0.044, graphite, cans, [0, 0.026, 0])
  cylinder(0.024, 0.034, 1.104, nickel, cans, [0, 0.579, 0])
  padded(0.222, 0.062, 0.35, 0.028, graphite, cans, [0, 1.128, 0])
  for (const z of [-0.068, 0.068]) {
    cable(
      [
        [-0.306, 0.638, z],
        [-0.36, 0.957, z],
        [-0.258, 1.15, z],
        [0, 1.212, z],
        [0.258, 1.15, z],
        [0.36, 0.957, z],
        [0.306, 0.638, z],
      ],
      0.021,
      nickel,
      cans,
    )
  }
  cable(
    [
      [-0.337, 1.044, 0],
      [-0.234, 1.155, 0],
      [0, 1.213, 0],
      [0.234, 1.155, 0],
      [0.337, 1.044, 0],
    ],
    0.088,
    rubber,
    cans,
  )
  for (const side of [-1, 1]) {
    for (const [x, r, d, mat] of [
      [0.24, 0.211, 0.133, rubber],
      [0.321, 0.219, 0.086, graphite],
      [0.37, 0.19, 0.027, nickel],
      [0.392, 0.17, 0.03, rubber],
    ]) {
      const cup = cylinder(r, r, d, mat, cans, [x * side, 0.599, 0])
      cup.rotation.z = Math.PI / 2
      cup.scale.x = 1.12
    }
  }
  cable(
    [
      [0.329, 0.409, 0],
      [0.374, 0.076, 0.165],
      [0.104, 0.016, 0.408],
      [-0.297, 0.016, 0.485],
      [-0.519, 0.024, 0.384],
      [-0.637, 0.16, 0.169],
    ],
    0.014,
    rubber,
    cans,
  )
  for (const [x, z, w, d] of [
    [0.25, 0.4, 5, 2.85],
    [-2.29, -0.68, 1.58, 0.91],
    [2.79, 0.574, 1.11, 0.82],
  ])
    contactShadow(x, z, w, d, 0.9, desk, 0.012)

  // A lattice transmission mast beyond the glass.
  const tower = new THREE.Group()
  tower.position.set(1.1, -1.33, -34)
  tower.scale.set(0.71, 0.89, 0.71)
  exterior.add(tower)
  const iron = material({ color: "#5a3534", emissive: "#57201a", emissiveIntensity: 0.51 })
  const whiteSteel = material({ color: "#aaaa99", emissive: "#a07e59", emissiveIntensity: 0.77 })
  const tiers = [
    [-5, 1.69],
    [0.5, 1.01],
    [3.3, 0.57],
    [5.26, 0.306],
    [7.76, 0.135],
    [9.85, 0.034],
  ]
  for (let i = 1; i < tiers.length; i++) {
    const [lo, r] = tiers[i - 1],
      [hi, s] = tiers[i],
      steel = i % 2 ? iron : whiteSteel
    for (const side of [-1, 1]) {
      rod([side * r, lo, 0], [side * s, hi, 0], 0.07, steel, tower)
      rod([side * r, lo, 0], [-side * s, hi, 0], 0.036, steel, tower)
    }
    if (i === 2 || i === 4) box(s * 3.9, 0.24, 0.78, whiteSteel, tower, [0, hi, 0])
  }
  cylinder(0.045, 0.062, 1.3, iron, tower, [0, 10.45, 0])
  mesh(new THREE.SphereGeometry(0.152, 10, 8), coral, tower, [0, 11.15, 0])

  // Short taps on the physical controls mirror the accessible HTML buttons.
  const ray = new THREE.Raycaster()
  const point = new THREE.Vector2()
  let press = null
  function startTap(event) {
    press = event.isPrimary && event.button === 0 ? event : null
  }
  function finishTap(event) {
    const down = press
    press = null
    if (
      !down ||
      down.pointerId !== event.pointerId ||
      Math.hypot(down.clientX - event.clientX, down.clientY - event.clientY) > 5
    )
      return
    const rect = renderer.domElement.getBoundingClientRect()
    point.set(
      ((event.clientX - rect.left) * 2) / rect.width - 1,
      1 - ((event.clientY - rect.top) * 2) / rect.height,
    )
    ray.setFromCamera(point, camera)
    const first = ray.intersectObjects(desk.children, true)[0]?.object
    if (first === sign) actions.listen()
    if (first === mapScreen) actions.next()
  }
  renderer.domElement.addEventListener("pointerdown", startTap)
  renderer.domElement.addEventListener("pointerup", finishTap)

  function updateBroadcast(channel) {
    const value = channel?.status === "playing"
    isPlaying = value
    coral.emissiveIntensity = value ? 3.8 : 0.08
    paintTally(value)
    sign.material.emissiveIntensity = value ? 2.55 : 0.64
    spill.intensity = value ? 1.9 : 0
    drawNetwork(channel)
    showCover(channel?.artwork)
    if (paused) draw()
  }

  const rug = mesh(new THREE.BoxGeometry(6.4, 6.1, 0.034), mats.rug, scene, [1.9, -0.009, 1.3])
  rug.rotation.x = -Math.PI / 2
  rug.rotation.z = -0.06
  rug.castShadow = false
  for (let i = 0; i < 50; i++) {
    const x = -3.07 + i * 0.125
    rod([x, -3.04, 0.014], [x, -3.15 - random() * 0.08, -0.008], 0.005, mats.linen, rug)
  }

  // Walnut listening console and analog equipment.
  const consoleGroup = new THREE.Group()
  consoleGroup.position.set(-5.55, 0, -5.12)
  scene.add(consoleGroup)
  padded(5.65, 1.12, 0.97, 0.025, mats.wood, consoleGroup, [0, 0.73, 0])
  padded(5.79, 0.09, 1.08, 0.022, mats.lacquerEdge, consoleGroup, [0, 1.34, 0])
  ;[-2.3, 2.3].forEach((x) =>
    [-0.31, 0.31].forEach((z) => cylinder(0.032, 0.055, 0.28, mats.bronze, consoleGroup, [x, 0.14, z], 12)),
  )
  const grilleMap = canvasTexture(128, 128, (ctx, w, h) => {
    ctx.fillStyle = "#66523a"
    ctx.fillRect(0, 0, w, h)
    for (let y = 0; y < h; y += 4) {
      ctx.fillStyle = y % 8 ? "#867050" : "#423d30"
      ctx.fillRect(0, y, w, 1)
    }
    for (let x = 0; x < w; x += 4) {
      ctx.fillStyle = "#4b463866"
      ctx.fillRect(x, 0, 1, h)
    }
  })
  const grille = material({ map: grilleMap, roughness: 0.92 })
  for (let i = 0; i < 3; i++) {
    box(1.75, 0.86, 0.045, grille, consoleGroup, [-1.88 + i * 1.88, 0.76, 0.5])
    rod(
      [-1.88 + i * 1.88 - 0.65, 1.06, 0.536],
      [-1.88 + i * 1.88 - 0.42, 1.06, 0.536],
      0.014,
      mats.brass,
      consoleGroup,
    )
  }
  const turntable = new THREE.Group()
  turntable.position.set(-0.85, 1.4, 0.04)
  consoleGroup.add(turntable)
  padded(1.57, 0.11, 0.88, 0.025, mats.wood, turntable, [0, 0.03, 0])
  box(1.53, 0.022, 0.85, mats.dark, turntable, [0, 0.087, 0])
  cylinder(0.065, 0.065, 0.034, mats.brass, turntable, [0.61, 0.11, 0.29])
  cylinder(0.42, 0.42, 0.055, mats.brass, turntable, [-0.18, 0.12, 0], 64)
  const record = cylinder(
    0.395,
    0.395,
    0.015,
    material({ color: "#142420", roughness: 0.24, metalness: 0.35 }),
    turntable,
    [-0.18, 0.158, 0],
    64,
  )
  const label = cylinder(
    0.105,
    0.105,
    0.017,
    material({ color: "#bca26a", roughness: 0.7 }),
    record,
    [0, 0.012, 0],
    32,
  )
  box(0.068, 0.002, 0.024, mats.dark, label, [0, 0.009, -0.055])
  cylinder(0.012, 0.012, 0.04, mats.brass, record, [0, 0.026, 0], 12)
  for (let i = 0; i < 12; i++) {
    const ring = mesh(
      new THREE.TorusGeometry(0.145 + i * 0.019, 0.0012, 4, 64),
      mats.lacquerEdge,
      record,
      [0, 0.012, 0],
    )
    ring.rotation.x = Math.PI / 2
  }
  rod([0.47, 0.13, -0.25], [0.47, 0.26, -0.25], 0.033, mats.brass, turntable)
  rod([0.47, 0.25, -0.25], [0.08, 0.25, 0.16], 0.014, mats.brass, turntable)
  box(0.075, 0.045, 0.12, mats.ivory, turntable, [0.08, 0.23, 0.16])
  // A compact brushed-metal receiver with a backlit tuning scale.
  const receiver = new THREE.Group()
  receiver.position.set(0.83, 1.57, 0.01)
  consoleGroup.add(receiver)
  const aluminum = material({ color: "#b8a483", metalness: 0.55, roughness: 0.38 })
  padded(1.49, 0.35, 0.77, 0.025, mats.wood, receiver, [0, 0, 0])
  box(1.45, 0.31, 0.015, aluminum, receiver, [0, 0, 0.39])
  const dial = canvasTexture(512, 64, (ctx, w, h) => {
    ctx.fillStyle = "#35291d"
    ctx.fillRect(0, 0, w, h)
    ctx.fillStyle = "#ffba57"
    for (let i = 0; i < 81; i++) ctx.fillRect(15 + i * 6, 16, 2, i % 5 ? 12 : 28)
    ctx.fillRect(14, 48, 484, 2)
    ctx.fillStyle = "#ff5622"
    ctx.fillRect(331, 4, 6, 56)
  })
  box(
    0.89,
    0.115,
    0.016,
    material({ map: dial, emissiveMap: dial, emissive: "#ffce8c", emissiveIntensity: 2 }),
    receiver,
    [-0.18, 0.067, 0.407],
  )
  for (const x of [-0.57, -0.39, -0.21, -0.03, 0.15, 0.49]) {
    const r = x === 0.49 ? 0.116 : 0.047
    cylinder(r, r, 0.08, aluminum, receiver, [x, x === 0.49 ? 0 : -0.072, 0.44]).rotation.x = Math.PI / 2
  }
  const paperCone = material({ color: "#544b41", roughness: 0.77, side: THREE.DoubleSide })
  function speaker(x) {
    const group = new THREE.Group()
    group.position.set(x, 1.4, -0.02)
    consoleGroup.add(group)
    padded(0.77, 1.13, 0.65, 0.027, mats.wood, group, [0, 0.56, 0])
    padded(0.67, 1.03, 0.04, 0.015, mats.dark, group, [0, 0.56, 0.337])
    for (const [y, radius] of [
      [0.37, 0.242],
      [0.855, 0.105],
    ]) {
      const cone = new THREE.CylinderGeometry(radius, radius * 0.31, radius * 0.21, 40, 1, true)
      mesh(cone, paperCone, group, [0, y, 0.388]).rotation.x = Math.PI / 2
      const cap = mesh(new THREE.SphereGeometry(radius * 0.38, 20, 12), mats.lacquerEdge, group, [0, y, 0.382])
      cap.scale.z = 0.46
      mesh(new THREE.TorusGeometry(radius, 0.018, 8, 40), mats.lacquer, group, [0, y, 0.412])
      mesh(new THREE.TorusGeometry(radius + 0.024, 0.006, 6, 40), aluminum, group, [0, y, 0.397])
    }
    box(0.099, 0.024, 0.008, aluminum, group, [0, 0.078, 0.36])
  }
  speaker(-2.15)
  speaker(2.15)
  for (const x of [-2.15, -0.85, 0.83, 2.15]) contactShadow(x, 0, 1.7, 1, 0.85, consoleGroup, 1.389)
  // Record shelving and original graphic sleeves.
  box(4.88, 0.095, 0.42, mats.wood, scene, [-5.91, 3.09, -5.79])
  const sleeveColors = ["#a78b60", "#374c47", "#bdb298", "#7b5740", "#697765", "#b59c73", "#374440"]
  const spines = sleeveColors.map((color, i) => {
    const jacket = canvasTexture(48, 512, (ctx, w, h) => {
      ctx.fillStyle = color
      ctx.fillRect(0, 0, w, h)
      ctx.fillStyle = [1, 3, 6].includes(i) ? "#e6dac1" : "#38312c"
      ctx.fillRect(5, 18, 38, 4)
      ctx.fillRect(5, 26, 38, 2)
      ctx.font = "17px Georgia"
      ctx.translate(17, 56)
      ctx.rotate(Math.PI / 2)
      ctx.fillText(
        ["Still Life", "Blue Hour", "Nocturne", "Letters", "Resonance", "Passages", "Daybreak"][i],
        0,
        0,
      )
      ctx.fillText("ST — 0" + (i + 1), 347, 0)
    })
    return material({ map: jacket, roughness: 0.83 })
  })
  for (const start of [-8.22, -5.83]) {
    for (let i = 0; i < 17; i++) {
      const h = 0.89 + random() * 0.08
      const mat = spines[Math.floor(random() * spines.length)]
      const sleeve = box(0.046, h, 0.34, mat, scene, [start + i * 0.049, 3.138 + h / 2, -5.79 + random() * 0.03])
      sleeve.rotation.z = i > 13 ? -0.068 : 0
    }
  }
  // Small picture ledges hold alternating pressings and sleeve art.
  const vinyl = canvasTexture(512, 512, (ctx, w, h) => {
    const sheen = ctx.createConicGradient(0.2, w / 2, h / 2)
    ;["#10121a", "#424851", "#11121a", "#171922", "#53535b", "#10121a"].forEach((color, i) =>
      sheen.addColorStop(i / 5, color),
    )
    ctx.fillStyle = sheen
    ctx.fillRect(0, 0, w, h)
    ctx.strokeStyle = "#080b1066"
    for (let r = 84; r < 253; r += 4) {
      ctx.beginPath()
      ctx.arc(256, 256, r, 0, Math.PI * 2)
      ctx.stroke()
    }
  })
  const pressing = material({ map: vinyl, roughness: 0.31, metalness: 0.32 })
  const disc = new THREE.CircleGeometry(0.51, 64)
  const sticker = new THREE.CircleGeometry(0.155, 32)
  for (const [i, x] of [-7.88, -5.48, -4.28].entries()) {
    const y = i === 2 ? 3.648 : 4.976
    mesh(disc, pressing, scene, [x, y, -5.79])
    mesh(sticker, material({ color: sleeveColors[i] }), scene, [x, y, -5.783])
    mesh(new THREE.CircleGeometry(0.014, 12), mats.dark, scene, [x, y, -5.779])
  }
  for (const x of [-7.88, -6.68, -5.48, -4.28]) {
    box(1.13, 0.052, 0.39, mats.wood, scene, [x, 4.44, -5.805])
  }
  for (const [i, x] of [-6.68, -6.68, -4.28].entries()) {
    const cover = canvasTexture(256, 256, (ctx, w, h) => {
      ctx.fillStyle = ["#e7c89f", "#25373b", "#b75235"][i]
      ctx.fillRect(0, 0, w, h)
      ctx.fillStyle = ["#bd4e2e", "#d99854", "#f7c388"][i]
      ctx.beginPath()
      ctx.arc(128, 112, 72, 0, 2 * Math.PI)
      ctx.fill()
      ctx.fillStyle = ["#293939", "#76988b", "#492d31"][i]
      for (let j = 0; j < 9; j++) ctx.fillRect(0, 105 + j * 10, w, 2 + j * 0.9)
      ctx.font = "bold 14px Georgia"
      ctx.fillText(["S O L", "D U S K", "E C H O"][i], 18, 232)
    })
    box(1.05, 1.05, 0.06, material({ map: cover }), scene, [x, i === 0 ? 3.662 : 4.99, -5.76])
  }
  contactShadow(-5.55, -4.9, 6.4, 2.6, 0.55)

  // Slatted acoustic treatment, framed original artwork, and a quiet lounge chair.
  padded(0.08, 3.58, 4.19, 0.03, mats.dark, scene, [-8.958, 4.55, -1.445])
  for (let i = 0; i < 18; i++) padded(0.095, 3.5, 0.146, 0.012, mats.wood, scene, [-8.87, 4.55, -3.4 + i * 0.23])
  const artMap = canvasTexture(512, 640, (ctx, w, h) => {
    ctx.fillStyle = "#b8ad91"
    ctx.fillRect(0, 0, w, h)
    ctx.fillStyle = "#374c47"
    ctx.beginPath()
    ctx.arc(256, 270, 150, 0, Math.PI * 2)
    ctx.fill()
    ctx.strokeStyle = "#c6b994"
    ctx.lineWidth = 1
    for (let i = 0; i < 15; i++) {
      ctx.beginPath()
      ctx.arc(256, 270, 20 + i * 9, 0, Math.PI * 2)
      ctx.stroke()
    }
    ctx.fillStyle = "#46564c"
    ctx.font = "18px Georgia"
    ctx.textAlign = "center"
    ctx.fillText("S O U N D   I N   R E P O S E", 256, 540)
  })
  const art = mesh(
    new THREE.PlaneGeometry(1.52, 1.9),
    material({ map: artMap, roughness: 0.85 }),
    scene,
    [-8.765, 3.5, 2.1],
  )
  art.rotation.y = Math.PI / 2
  const rooms = {
    Walnut: ["#1d3741", "#b59b7e", "#486960", "#b9aa88"],
    Indigo: ["#23274e", "#826670", "#344b88", "#c9c1e8"],
    Clay: ["#6b3a31", "#daa57a", "#852e21", "#edc696"],
  }
  function setRoom(room) {
    const colors = rooms[room] ?? rooms.Walnut
    ;[mats.plaster, mats.wood, mats.fabric, mats.linen].forEach((m,i) => m.color.set(colors[i]))
    draw()
  }
  let coverUrl
  function showCover(url) {
    if (url === coverUrl) return
    coverUrl = url
    if (art.material.map !== artMap) {
      textures.delete(art.material.map)
      art.material.map.dispose()
      art.material.map = artMap
    }
    if (!url || !url.startsWith("/api/artwork/")) return
    const image = new Image()
    image.onload = () => {
      if (disposed || url !== coverUrl) return
      art.material.map = canvasTexture(512, 640, (ctx, w, h) => {
        ctx.drawImage(artMap.image, 0, 0, w, h)
        const size = Math.min(image.width, image.height)
        ctx.drawImage(image, (image.width-size)/2, (image.height-size)/2, size, size, 24, 30, 464, 464)
      })
      draw()
    }
    image.src = url
  }
  box(0.08, 2.03, 1.65, mats.wood, scene, [-8.82, 3.5, 2.1])
  const chair = new THREE.Group()
  chair.position.set(-5.3, 0, 0.8)
  chair.rotation.y = 0.36
  scene.add(chair)
  const seat = padded(1.58, 0.4, 1.39, 0.18, mats.fabric, chair, [0, 0.62, 0])
  seat.rotation.x = -0.04
  const back = padded(1.78, 1.45, 0.45, 0.216, mats.fabric, chair, [0, 1.24, -0.63])
  back.rotation.x = -0.21
  padded(1.88, 0.16, 1.46, 0.056, mats.wood, chair, [0, 0.402, -0.01])
  for (const side of [-1, 1]) {
    const arm = padded(0.31, 0.76, 1.56, 0.15, mats.fabric, chair, [0.862 * side, 0.839, -0.05])
    arm.rotation.x = 0.11
    arm.rotation.z = -0.098 * side
    for (const z of [-0.53, 0.53]) {
      rod([side * 0.85, -0.02, z * 1.15], [side * 0.736, 0.41, z], 0.054, mats.wood, chair)
      contactShadow(side * 0.85, z * 1.15, 0.46, 0.46, 0.93, chair)
    }
  }
  const cushion = padded(
    0.72,
    0.68,
    0.33,
    0.154,
    material({ color: "#c5794d", map: weave, bumpMap: weave, bumpScale: 0.024, roughness: 1 }),
    chair,
    [0.28, 1.112, -0.24],
  )
  cushion.rotation.set(-0.26, -0.3, -0.24)
  contactShadow(-5.3, 0.8, 3.85, 3.24, 0.96)
  const sideTable = new THREE.Group()
  sideTable.position.set(-3.45, 0, 1.05)
  scene.add(sideTable)
  cylinder(0.58, 0.58, 0.075, mats.wood, sideTable, [0, 0.72, 0], 48)
  cylinder(0.06, 0.1, 0.7, mats.bronze, sideTable, [0, 0.35, 0], 20)
  cylinder(0.33, 0.36, 0.045, mats.bronze, sideTable, [0, 0.025, 0], 32)
  cylinder(0.085, 0.085, 0.27, mats.ivory, sideTable, [0.12, 0.9, 0], 24)
  const flame = mesh(
    new THREE.SphereGeometry(0.025, 12, 8),
    new THREE.MeshBasicMaterial({ color: new THREE.Color("#ffce83").multiplyScalar(5) }),
    sideTable,
    [0.12, 1.06, 0],
  )
  flame.scale.y = 1.8
  materials.add(flame.material)
  const candleLight = new THREE.PointLight("#ffc487", 1.6, 3, 2)
  candleLight.position.set(0.12, 1.16, 0)
  sideTable.add(candleLight)
  contactShadow(0, 0, 1.29, 1.29, 0.91, sideTable)
  const ceramic = material({ color: "#c9b08d", roughness: 0.29 })
  const mug = new THREE.Group()
  mug.position.set(-0.186, 0.76, 0.18)
  sideTable.add(mug)
  const profile = [
    [0, 0],
    [0.072, 0],
    [0.098, 0.018],
    [0.113, 0.182],
    [0.108, 0.19],
    [0.098, 0.182],
    [0.09, 0.034],
    [0, 0.034],
  ]
  mesh(
    new THREE.LatheGeometry(
      profile.map(([x, y]) => new THREE.Vector2(x, y)),
      36,
    ),
    ceramic,
    mug,
  )
  cylinder(0.098, 0.096, 0.008, material({ color: "#271109", roughness: 0.23 }), mug, [0, 0.157, 0])
  mesh(new THREE.TorusGeometry(0.065, 0.014, 8, 26), ceramic, mug, [-0.112, 0.098, 0])
  contactShadow(-0.186, 0.18, 0.41, 0.4, 0.85, sideTable, 0.761)
  contactShadow(0.12, 0, 0.37, 0.37, 0.85, sideTable, 0.761)

  // A shaded floor lamp and a plant soften the architectural edges.
  const lamp = new THREE.Group()
  lamp.position.set(-7.35, 0, -2.72)
  scene.add(lamp)
  cylinder(0.33, 0.38, 0.055, mats.bronze, lamp, [0, 0.03, 0])
  cylinder(0.026, 0.04, 3.3, mats.brass, lamp, [0, 1.68, 0], 16)
  const shadeProfile = [
    [0.69, -0.325],
    [0.67, -0.3],
    [0.56, -0.16],
    [0.46, 0.06],
    [0.395, 0.32],
  ]
  const shade = mesh(
    new THREE.LatheGeometry(
      shadeProfile.map(([x, y]) => new THREE.Vector2(x, y)),
      56,
    ),
    material({
      color: "#cfbb93",
      roughness: 1,
      side: THREE.DoubleSide,
      emissive: "#b2783d",
      emissiveIntensity: 2.1,
    }),
    lamp,
    [0, 3.18, 0],
  )
  for (const [r, y] of [
    [0.69, 2.855],
    [0.395, 3.5],
  ]) {
    mesh(new THREE.TorusGeometry(r, 0.012, 6, 48), mats.brass, lamp, [0, y, 0]).rotation.x = Math.PI / 2
  }
  contactShadow(-7.35, -2.72, 1.45, 1.45, 0.92)
  const pleats = canvasTexture(512, 32, (ctx, w, h) => {
    ctx.fillStyle = "#fff3da"
    ctx.fillRect(0, 0, w, h)
    for (let x = 0; x < w; x++) {
      ctx.fillStyle = `rgba(110,67,33,${0.22 * (1 + Math.cos((x * Math.PI) / 4))})`
      ctx.fillRect(x, 0, 1, h)
    }
  })
  shade.material.map = shade.material.emissiveMap = pleats
  lamp.traverse((part) => {
    part.castShadow = false
  })
  const bulb = new THREE.PointLight("#ffa863", 23, 8, 2)
  bulb.position.set(0, 2.98, 0)
  lamp.add(bulb)
  bulb.castShadow = true
  bulb.shadow.mapSize.set(384, 384)
  bulb.shadow.camera.near = 0.15
  bulb.shadow.camera.far = 8
  bulb.shadow.bias = -0.001
  bulb.shadow.normalBias = 0.025
  const plant = new THREE.Group()
  plant.position.set(7.38, 0, -4.83)
  scene.add(plant)
  cylinder(0.46, 0.33, 0.68, mats.pot, plant, [0, 0.34, 0], 32)
  cylinder(0.48, 0.48, 0.08, mats.pot, plant, [0, 0.67, 0], 32)
  cylinder(0.4, 0.4, 0.015, mats.dark, plant, [0, 0.716, 0], 32)
  // Each blade curves along its midrib, then droops towards the tip.
  for (let i = 0; i < 19; i++) {
    const angle = i * 2.4,
      h = 1 + random() * 1.76,
      reach = 0.23 + random() * 0.5
    const base = [Math.cos(angle) * reach, 0.68 + h, Math.sin(angle) * reach]
    rod([0, 0.7, 0], base, 0.013, mats.leaf, plant)
    const blade = new THREE.PlaneGeometry(1, 1, 8, 18)
    const pos = blade.attributes.position
    for (let j = 0; j < pos.count; j++) {
      const u = pos.getY(j) + 0.5,
        v = pos.getX(j)
      const span = Math.sin(u * Math.PI) ** 0.78
      pos.setXYZ(j, 0.51 * v * span, 0.72 * u - 0.61 * u * u + 0.15 * Math.abs(v) * span, 0.83 * u)
    }
    blade.computeVertexNormals()
    const leaf = mesh(blade, mats.leaf, plant, base)
    leaf.rotation.set(-random() * 0.85, Math.PI / 2 - angle, 0, "YXZ")
  }
  contactShadow(7.38, -4.83, 1.7, 1.7, 0.48)

  // Slow, sparse dust and a translucent sun wash sell the stillness.
  const dustGeo = new THREE.BufferGeometry(),
    dustPositions = new Float32Array(105 * 3)
  for (let i = 0; i < 105; i++) {
    dustPositions[i * 3] = -7 + random() * 15
    dustPositions[i * 3 + 1] = 0.5 + random() * 5.7
    dustPositions[i * 3 + 2] = -5.5 + random() * 10
  }
  dustGeo.setAttribute("position", new THREE.BufferAttribute(dustPositions, 3))
  const dust = new THREE.Points(
    geometry(dustGeo),
    new THREE.PointsMaterial({
      color: "#f5dcad",
      size: 0.017,
      transparent: true,
      opacity: 0.34,
      depthWrite: false,
      blending: THREE.AdditiveBlending,
    }),
  )
  materials.add(dust.material)
  scene.add(dust)
  const beamMat = new THREE.MeshBasicMaterial({
    map: glowMap,
    color: "#eac28b",
    transparent: true,
    opacity: 0.04,
    depthWrite: false,
    blending: THREE.AdditiveBlending,
    side: THREE.DoubleSide,
  })
  materials.add(beamMat)
  const beam = mesh(new THREE.PlaneGeometry(7, 7), beamMat, scene, [2.3, 0.025, -1.8])
  beam.rotation.x = -Math.PI / 2
  beam.rotation.z = -0.4
  beam.castShadow = false

  // Linear-light keyframes. Dawn and dusk bridge the night palette without
  // turning on direct sunlight while the sun is below the horizon.
  const night = { sky: [0.024, 0.045, 0.124], top: [0.003, 0.006, 0.027], tint: "#889fff", day: 0, height: -0.1 }
  const lighting = [
    [5, night],
    [6, { sky: [0.87, 0.36, 0.26], top: [0.09, 0.14, 0.36], tint: "#ffbc93", day: 0.2, height: 0 }],
    [8, { sky: [1.28, 0.96, 0.71], top: [0.25, 0.56, 0.95], tint: "#ffe0ba", day: 0.81, height: 0.087 }],
    [12, { sky: [0.71, 1.18, 1.66], top: [0.046, 0.29, 0.94], tint: "#f5faff", day: 1, height: 0.52 }],
    [15, { sky: [1.57, 1.12, 0.67], top: [0.2, 0.44, 0.79], tint: "#ffd798", day: 0.94, height: 0.18 }],
    [17.5, { sky: [1.55, 0.48, 0.16], top: [0.19, 0.27, 0.45], tint: "#ffae62", day: 0.78, height: 0.048 }],
    [18, { sky: [0.84, 0.21, 0.135], top: [0.084, 0.056, 0.21], tint: "#ff9061", day: 0.18, height: 0 }],
    [19, night],
  ]
  const previews = { Morning: 8, Noon: 12, Afternoon: 15, Evening: 17.5, Night: 0 }
  let mode = "clock",
    coordinates = null,
    request = 0,
    lastHour
  function updateLight() {
    if (disposed || document.hidden) return
    const hour = previews[mode] ?? lightingHour(new Date(), coordinates)
    const t = THREE.MathUtils.clamp(hour, 5, 19)
    if (t === lastHour) return
    lastHour = t
    actions.phase(
      hour < 5.5 || hour >= 19
        ? "Night"
        : hour < 11
          ? "Morning"
          : hour < 13
            ? "Noon"
            : hour < 17
              ? "Afternoon"
              : "Evening",
    )
    const index = lighting.findIndex(([time], i) => i > 0 && time >= t)
    const [start, a] = lighting[index - 1],
      [end, b] = lighting[index]
    const blend = THREE.MathUtils.smoothstep(t, start, end)
    const day = (daylight.value = THREE.MathUtils.lerp(a.day, b.day, blend))
    horizon.value.fromArray(a.sky).lerp(new THREE.Color(...b.sky), blend)
    zenith.value.fromArray(a.top).lerp(new THREE.Color(...b.top), blend)
    const height = THREE.MathUtils.lerp(a.height, b.height, blend)
    sunRay.value.set(-0.49 + (t - 6) * 0.017, height, -1)
    sunlight.color.set(a.tint).lerp(new THREE.Color(b.tint), blend)
    sunlight.position.set(2 + sunRay.value.x * 15, 4 + Math.max(0, height) * 21, -12)
    sunlight.intensity = 5.7 * day * THREE.MathUtils.smoothstep(height, 0, 0.045)
    windowFill.color.copy(sunlight.color)
    windowFill.intensity = 0.5 + 2.9 * day
    hemi.color.set("#8498de").lerp(new THREE.Color("#d7e6e1"), day)
    hemi.intensity = 0.25 + day * 0.84
    scene.environmentIntensity = 0.105 + 0.36 * day
    bulb.intensity = 32 - 21 * day
    shade.material.emissiveIntensity = 3.1 - 2.25 * day
    candleLight.intensity = 2.8 - 1.55 * day
    bounce.intensity = 1.25 + day * 1.25
    deskLight.intensity = 48 - day * 34
    interiorFill.intensity = 16 - day * 7
    voile.emissiveIntensity = day
    beamMat.opacity = 0.04 * day
    reflectRoom()
    renderer.shadowMap.needsUpdate = true
    vistaDirty = true
    if (paused) draw()
  }
  function changeLighting(value) {
    if (value === mode) return
    const id = ++request
    mode = value
    coordinates = null
    updateLight()
    if (mode !== "solar") return
    const fallback = () => {
      if (!disposed && id === request) actions.locationUnavailable()
    }
    if (!navigator.geolocation) return fallback()
    navigator.geolocation.getCurrentPosition(
      ({ coords }) => {
        if (disposed || id !== request) return
        coordinates = {
          latitude: Math.round(coords.latitude * 10) / 10,
          longitude: Math.round(coords.longitude * 10) / 10,
        }
        updateLight()
      },
      fallback,
      { timeout: 10000, maximumAge: 900000 },
    )
  }

  const portraitHome = {
    position: new THREE.Vector3(5.4, 5.38, 14.95),
    target: new THREE.Vector3(1.83, 1.32, -0.15),
  }
  const consoleView = {
    position: new THREE.Vector3(2.15, 4.29, 6.53),
    target: new THREE.Vector3(-0.41, 2.43, -0.73),
  }
  const portraitConsole = {
    position: new THREE.Vector3(1.69, 4.66, 8.57),
    target: new THREE.Vector3(0.19, 1.79, -0.54),
  }
  let portrait,
    viewingConsole = false
  function presetForView() {
    if (viewingConsole) return portrait ? portraitConsole : consoleView
    return portrait ? portraitHome : home
  }
  function moveCamera(showConsole, animate = true) {
    viewingConsole = showConsole
    const preset = presetForView()
    cameraTween = null
    if (paused || !animate) {
      camera.position.copy(preset.position)
      controls.target.copy(preset.target)
      controls.update()
      if (!paused) draw()
      return
    }
    cameraTween = {
      start: performance.now(),
      fromPosition: camera.position.clone(),
      fromTarget: controls.target.clone(),
      toPosition: preset.position.clone(),
      toTarget: preset.target.clone(),
    }
    wake()
  }
  function resetCamera() {
    moveCamera(false)
  }
  function focusDesk() {
    moveCamera(!viewingConsole)
  }
  function resize() {
    const width = container.clientWidth,
      height = container.clientHeight
    camera.aspect = width / height
    const wasPortrait = portrait
    portrait = camera.aspect < 0.8
    camera.fov = portrait ? 51 : 43
    camera.updateProjectionMatrix()
    renderer.setSize(width, height)
    composer.setSize(width, height)
    aperture.uniforms.stepUV.value.set(0.0037 / camera.aspect, 0.0037)
    const focusScale = Math.min(0.85, 640 / height)
    vista.setSize(Math.ceil(width * focusScale), Math.ceil(height * focusScale))
    vistaDirty = true
    if (portrait !== wasPortrait) moveCamera(viewingConsole, false)
    else draw()
  }
  // Coalesce initial resize, light, camera and channel updates into one frame.
  let pendingDraw = 0
  function draw() {
    if (disposed || pendingDraw) return
    pendingDraw = requestAnimationFrame(renderScene)
  }
  function renderScene() {
    pendingDraw = 0
    if (disposed) return
    if (vistaDirty) {
      renderer.setRenderTarget(vista)
      renderer.render(exterior, camera)
      renderer.setRenderTarget(null)
      vistaDirty = false
    }
    composer.render()
  }
  function animate(now) {
    frameId = 0
    if (disposed || paused || document.hidden) return
    const dt = Math.min((now - previousTime) / 1000, 0.05)
    const elapsed = now - previousTime
    previousTime = now
    // Ignore tab suspension and smooth over occasional allocation stalls.
    if (!software && elapsed > 0 && elapsed < 250) {
      frameMillis += elapsed
      if (++frameCount === 90) {
        const mean = frameMillis / frameCount
        const next = mean > 36 ? Math.max(0.65, renderScale - 0.2)
          : mean < 19 ? Math.min(maxScale, renderScale + 0.1) : renderScale
        if (next !== renderScale) {
          renderScale = next
          renderer.setPixelRatio(next)
          composer.setPixelRatio(next)
        }
        frameMillis = frameCount = 0
      }
    }
    if (cameraTween) {
      const t = Math.min((now - cameraTween.start) / 1400, 1),
        eased = t * t * (3 - 2 * t)
      camera.position.lerpVectors(cameraTween.fromPosition, cameraTween.toPosition, eased)
      controls.target.lerpVectors(cameraTween.fromTarget, cameraTween.toTarget, eased)
      if (t === 1) cameraTween = null
    }
    if (isPlaying) record.rotation.y -= (dt * 2 * Math.PI * (100 / 3)) / 60
    // Meter the local monitor feed only. Silence and disconnected streams park left.
    needles.forEach((needle, i) => {
      const rms = actions.level(i)
      const db = 20 * Math.log10(Math.max(0.001, rms))
      const target = 0.89 - 1.78 * THREE.MathUtils.clamp((db + 48) / 48, 0, 1)
      needle.rotation.z = THREE.MathUtils.damp(needle.rotation.z, target, 12, dt)
    })
    dust.rotation.y += dt * 0.003
    dust.position.y = Math.sin(now * 0.00012) * 0.055
    controls.update()
    draw()
    frameId = requestAnimationFrame(animate)
  }
  function wake() {
    if (!disposed && !paused && !document.hidden && !frameId) {
      previousTime = performance.now()
      frameId = requestAnimationFrame(animate)
    }
  }
  function setPaused(value) {
    updateClock()
    paused = value
    controls.enableDamping = !value
    if (frameId) cancelAnimationFrame(frameId)
    frameId = 0
    cameraTween = null
    if (paused) draw()
    else wake()
  }

  controls.addEventListener("start", () => {
    cameraTween = null
  })
  controls.addEventListener("change", () => {
    vistaDirty = true
    // The same orbit angle can clear the ceiling when zoomed out.
    if (camera.position.y > 6.9) {
      camera.position.y = 6.9
      camera.lookAt(controls.target)
    }
    if (paused && !frameId) draw()
  })
  function onVisibility() {
    if (document.hidden) {
      if (frameId) cancelAnimationFrame(frameId)
      frameId = 0
    } else {
      updateLight()
      if (paused) draw()
      else wake()
    }
  }
  function onKey(event) {
    if (!["ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown", "+", "=", "-", "Home"].includes(event.key)) return
    event.preventDefault()
    cameraTween = null
    if (event.key === "Home") {
      resetCamera()
      return
    }
    const offset = camera.position.clone().sub(controls.target),
      spherical = new THREE.Spherical().setFromVector3(offset)
    if (event.key === "ArrowLeft") spherical.theta -= 0.065
    if (event.key === "ArrowRight") spherical.theta += 0.065
    if (event.key === "ArrowUp") spherical.phi -= 0.045
    if (event.key === "ArrowDown") spherical.phi += 0.045
    if (event.key === "+" || event.key === "=") spherical.radius *= 0.92
    if (event.key === "-") spherical.radius *= 1.08
    spherical.theta = THREE.MathUtils.clamp(spherical.theta, controls.minAzimuthAngle, controls.maxAzimuthAngle)
    spherical.phi = THREE.MathUtils.clamp(spherical.phi, controls.minPolarAngle, controls.maxPolarAngle)
    spherical.radius = THREE.MathUtils.clamp(spherical.radius, controls.minDistance, controls.maxDistance)
    camera.position.copy(controls.target).add(new THREE.Vector3().setFromSpherical(spherical))
    controls.update()
  }
  function dispose() {
    renderer.domElement.removeEventListener("webglcontextlost", actions.unavailable)
    clearInterval(lightTimer)
    clearInterval(clockTimer)
    renderer.domElement.removeEventListener("pointerdown", startTap)
    renderer.domElement.removeEventListener("pointerup", finishTap)
    for (const batch of [buildings, knobs, caps, faders, marks]) batch.dispose()
    disposed = true
    cancelAnimationFrame(pendingDraw)
    if (frameId) cancelAnimationFrame(frameId)
    window.removeEventListener("resize", resize)
    document.removeEventListener("visibilitychange", onVisibility)
    container.removeEventListener("keydown", onKey)
    bulb.shadow.dispose()
    sunlight.shadow.dispose()
    controls.dispose()
    composer.passes.forEach((pass) => pass.dispose?.())
    composer.dispose()
    reflection.dispose()
    vista.dispose()
    geometries.forEach((item) => item.dispose())
    materials.forEach((item) => item.dispose())
    textures.forEach((item) => item.dispose())
    environment.dispose()
    renderer.dispose()
    renderer.domElement.remove()
  }
  window.addEventListener("resize", resize)
  document.addEventListener("visibilitychange", onVisibility)
  container.addEventListener("keydown", onKey)
  resize()
  updateLight()
  setPaused(paused)
  const lightTimer = setInterval(updateLight, 30000)
  const clockTimer = setInterval(() => {
    if (!document.hidden && !paused) updateClock()
  }, 1000)
  renderer.domElement.addEventListener("webglcontextlost", actions.unavailable, { once: true })
  return { updateBroadcast, setRoom, setPaused, resetCamera, focusDesk, changeLighting, dispose }
}
