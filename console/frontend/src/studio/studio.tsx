import { Link } from "@tanstack/react-router"
import {
  ArrowLeft,
  ChevronDown,
  Focus,
  Headphones,
  Pause,
  Play,
  Radio,
  RotateCcw,
  SkipForward,
  Square,
} from "lucide-react"
import { useEffect, useEffectEvent, useRef, useState } from "react"
import type { Playlist } from "@/lib/types"
import { since } from "@/lib/format"
import type { StudioScene } from "./scene"
import { useMonitor } from "./use-monitor"
import styles from "./studio.module.css"

interface StudioProps {
  playlists: Playlist[] | null
  error: string | null
  skipError: string | null
  skipping: string | null
  onSkip(name: string): Promise<void>
}

export function Studio({ playlists, error, skipError, skipping, onSkip }: StudioProps) {
  const [selected, setSelected] = useState("")
  const channels = playlists ?? []
  const current =
    channels.find((p) => p.name === selected) ?? channels.find((p) => p.status === "playing") ?? channels[0]
  const onAir = !error && current?.status === "playing"
  const monitor = useMonitor(onAir ? current.mount : null)
  const sceneRoot = useRef<HTMLDivElement>(null)
  const [scene, setScene] = useState<StudioScene | null>(null)
  const [fallback, setFallback] = useState(() => !window.WebGL2RenderingContext)
  const [light, setLight] = useState("clock")
  const [phase, setPhase] = useState("")
  const [locationFailed, setLocationFailed] = useState(false)
  const [paused, setPaused] = useState(
    () => window.matchMedia?.("(prefers-reduced-motion: reduce)").matches ?? true,
  )

  const listen = useEffectEvent(() => monitor.toggle())
  const next = useEffectEvent(() => {
    if (channels.length > 1) setSelected(channels[(channels.indexOf(current) + 1) % channels.length].name)
  })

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
          level: monitor.level,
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
  }, [monitor.level])

  useEffect(() => scene?.updateBroadcast(error ? null : (current ?? null)), [scene, current, error])
  useEffect(() => scene?.setPaused(paused), [scene, paused])
  useEffect(() => scene?.changeLighting(light), [scene, light])

  const message =
    error ??
    skipError ??
    (monitor.status === "error"
      ? "The stream could not be played. Try listening again."
      : locationFailed
        ? "Location unavailable. Using the local clock."
        : null)
  return (
    <main className={styles.studio}>
      <div
        ref={sceneRoot}
        className={styles.scene}
        tabIndex={scene ? 0 : -1}
        role="img"
        aria-label="Broadcast studio. Use arrow keys to orbit, plus and minus to zoom, and Home to reset."
      />
      <header>
        <div className={styles.brand}>
          <Radio aria-hidden />
          STATION <em>FM</em>
        </div>
        <span className={styles.chapter}>Broadcast studio</span>
        <Link to="/" hash="" activeOptions={{ includeHash: true }} className={styles.pill}>
          <ArrowLeft size={15} /> Status
        </Link>
      </header>
      {scene && (
        <>
          <label className={styles.light}>
            {phase} · {light === "solar" ? "Local sun" : light === "clock" ? "Local clock" : "Fixed"}
            <ChevronDown size={14} />
            <select
              aria-label="Studio lighting"
              value={light}
              onChange={(e) => {
                setLocationFailed(false)
                setLight(e.target.value)
              }}
            >
              <option value="clock">Follow local clock</option>
              <option value="solar">Use location for sunrise and sunset</option>
              {["Morning", "Noon", "Afternoon", "Evening", "Night"].map((name) => (
                <option key={name}>{name}</option>
              ))}
            </select>
          </label>
          <div className={styles.tools}>
            <button
              aria-label={paused ? "Resume motion" : "Pause motion"}
              title={paused ? "Resume motion" : "Pause motion"}
              onClick={() => setPaused(!paused)}
            >
              {paused ? <Play /> : <Pause />}
            </button>
            <button
              aria-label="Toggle desk close-up"
              title="Toggle desk close-up"
              onClick={() => scene.focusDesk()}
            >
              <Focus />
            </button>
            <button aria-label="Reset camera" title="Reset camera" onClick={() => scene.resetCamera()}>
              <RotateCcw />
            </button>
          </div>
          <p className={styles.hint}>Tap the sign to listen · Tap the map to switch · Drag to look around</p>
        </>
      )}
      {!scene && !fallback && !message && (
        <p role="status" className={styles.notice}>
          Loading studio…
        </p>
      )}
      {message && (
        <p role="alert" className={styles.notice}>
          {message}
        </p>
      )}
      <section className={styles.transport} aria-label="Broadcast controls">
        {fallback && <p role="status">3D view unavailable. Station controls are still available.</p>}
        {current && (
          <label className={styles.selector}>
            <span>Channel</span>
            <select value={current.name} aria-label="Channel" onChange={(e) => setSelected(e.target.value)}>
              {channels.map((p) => (
                <option key={p.name} value={p.name}>
                  {p.name} · {p.mount}
                </option>
              ))}
            </select>
          </label>
        )}
        <div className={styles.state} data-live={onAir}>
          {error
            ? "Status unavailable"
            : !playlists
              ? "Connecting"
              : !current
                ? "No playlists"
                : onAir
                  ? "On air"
                  : current.status}
          {current && !error && (
            <>
              <span>
                <Headphones size={14} /> {current.listeners} listening
              </span>
              {current.now && <span>{since(current.now.since_ms)} elapsed</span>}
            </>
          )}
        </div>
        <h1>
          {error
            ? "Signal lost"
            : !playlists
              ? "Tuning in…"
              : (current?.now?.title ?? current?.name ?? "No playlists yet")}
        </h1>
        <p>{!error && current?.now && (current.now.artist ?? "Unknown artist")}</p>
        {current && (
          <div className={styles.buttons}>
            <button disabled={!onAir} onClick={monitor.toggle}>
              {monitor.listening ? <Square size={14} fill="currentColor" /> : <Headphones size={17} />}
              {monitor.status === "connecting" ? "Cancel" : monitor.listening ? "Stop listening" : "Listen"}
            </button>
            <button
              disabled={!onAir || !!skipping}
              onClick={() => void onSkip(current.name)}
              aria-label={`Skip for everyone on ${current.name}`}
            >
              <SkipForward size={15} />
              {skipping === current.name ? "Skipping…" : "Skip for everyone"}
            </button>
          </div>
        )}
      </section>
    </main>
  )
}
