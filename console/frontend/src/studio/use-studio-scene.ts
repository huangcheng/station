import { useEffect, useEffectEvent, useRef, useState } from "react"
import type { Playlist } from "@/lib/types"
import type { StudioScene } from "./scene"

interface SceneOptions {
  channel: Playlist | null
  level(channel: number): number
  onListen(): void
  onNext(): void
}

export function useStudioScene({ channel, level, onListen, onNext }: SceneOptions) {
  const sceneRoot = useRef<HTMLDivElement>(null)
  const [scene, setScene] = useState<StudioScene | null>(null)
  const [fallback, setFallback] = useState(() => !window.WebGL2RenderingContext)
  const [light, setLight] = useState("clock")
  const [phase, setPhase] = useState("")
  const [locationFailed, setLocationFailed] = useState(false)
  const [paused, setPaused] = useState(
    () => window.matchMedia?.("(prefers-reduced-motion: reduce)").matches ?? true,
  )

  const listen = useEffectEvent(onListen)
  const next = useEffectEvent(onNext)

  useEffect(() => {
    const preference = window.matchMedia?.("(prefers-reduced-motion: reduce)")
    const reduce = () => {
      if (preference?.matches) setPaused(true)
    }
    preference?.addEventListener("change", reduce)
    return () => preference?.removeEventListener("change", reduce)
  }, [])

  useEffect(() => {
    const root = sceneRoot.current!
    if (!window.WebGL2RenderingContext) return
    let cancelled = false
    let studio: StudioScene | undefined
    function unavailable() {
      if (cancelled) return
      studio?.dispose()
      studio = undefined
      root.replaceChildren()
      setScene(null)
      setFallback(true)
    }
    void import("./scene")
      .then(({ createStudio }) => {
        if (cancelled) return
        studio = createStudio(root, {
          listen,
          next,
          level,
          phase: setPhase,
          unavailable,
          locationUnavailable() {
            setLight("clock")
            setLocationFailed(true)
          },
        })
        setScene(studio)
      })
      .catch(unavailable)
    return () => {
      cancelled = true
      studio?.dispose()
    }
  }, [level])

  useEffect(() => scene?.updateBroadcast(channel), [scene, channel])
  useEffect(() => scene?.setPaused(paused), [scene, paused])
  useEffect(() => scene?.changeLighting(light), [scene, light])

  function changeLight(value: string) {
    setLocationFailed(false)
    setLight(value)
  }

  return { sceneRoot, scene, fallback, light, changeLight, phase, locationFailed, paused, setPaused }
}
