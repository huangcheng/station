import { STATUS_HASH, StudioMenu } from "@/components/navigation"
import { Link } from "@tanstack/react-router"
import {
  ArrowLeft,
  ChevronDown,
  Focus,
  Headphones,
  Pause,
  Play,
  RotateCcw,
  SkipForward,
  Square,
} from "lucide-react"
import { useState } from "react"
import type { Broadcast } from "@/hooks/use-broadcast"
import { since } from "@/lib/format"
import { useStudioScene } from "./use-studio-scene"
import { useMonitor } from "./use-monitor"
import styles from "./studio.module.css"

export function Studio({ channels, loading, error, warning, skipError, skipping, onSkip }: Broadcast) {
  const [selected, setSelected] = useState("")
  const current = channels.find((p) => p.mount === selected) ?? channels[0]
  const playlist = current?.playlist
  const onAir = !error && current?.status === "playing"
  const monitor = useMonitor(onAir ? current.mount : null)
  const { sceneRoot, scene, fallback, light, changeLight, phase, locationFailed, paused, setPaused } =
    useStudioScene({
      channel: error ? null : (current ?? null),
      level: monitor.level,
      onListen: monitor.toggle,
      onNext() {
        if (channels.length > 1)
          setSelected(channels[(channels.indexOf(current) + 1) % channels.length].mount)
      },
    })

  const message =
    error ??
    skipError ??
    monitor.notice ??
    (monitor.status === "error"
      ? "The stream could not be played. Try listening again."
      : locationFailed
        ? "Location unavailable. Using the local clock."
        : warning)
  return (
    <main className={styles.studio}>
      <title>Broadcast studio · Station Console</title>
      <div
        ref={sceneRoot}
        className={styles.scene}
        tabIndex={scene ? 0 : -1}
        role="img"
        aria-label="Broadcast studio. Use arrow keys to orbit, plus and minus to zoom, and Home to reset."
      />
      {fallback && (
        <svg className={styles.mast} aria-hidden="true" viewBox="0 0 600 420" fill="none">
          {Array.from({ length: 12 }, (_, i) => (
            <circle
              key={i}
              cx="300"
              cy="160"
              r={35 + i * 20}
              stroke="currentColor"
              opacity={0.46 - i * 0.033}
            />
          ))}
          <path d="M300 160L255 397H345Z" fill="#142222" stroke="currentColor" strokeWidth="3" />
          <path
            d="M283 250L324 287L268 329L345 397M317 250L276 287L332 329L255 397M192 397H408"
            stroke="currentColor"
            strokeWidth="2"
          />
          <circle cx="300" cy="160" r="16" fill="#ff985f" />
        </svg>
      )}
      <header>
        <div className={styles.brand}>
          <img src="/favicon.svg" alt="" width="32" height="32" />
          STATION <em>FM</em>
        </div>
        <span className={styles.chapter}>Broadcast studio</span>
        <div className="flex gap-2">
          <Link
            to="/console"
            hash={STATUS_HASH}
            activeOptions={{ includeHash: true }}
            className={styles.pill}
          >
            <ArrowLeft size={15} /> Status
          </Link>
          <StudioMenu className={styles.pill} />
        </div>
      </header>
      {scene && (
        <>
          <label className={styles.light}>
            {phase} · {light === "solar" ? "Local sun" : light === "clock" ? "Local clock" : "Fixed"}
            <ChevronDown size={14} />
            <select aria-label="Studio lighting" value={light} onChange={(e) => changeLight(e.target.value)}>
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
            <span>Channel · {channels.length}</span>
            <select value={current.mount} aria-label="Channel" onChange={(e) => setSelected(e.target.value)}>
              {channels.map((p) => (
                <option key={p.mount} value={p.mount}>
                  {p.mount} ·{" "}
                  {p.playlist ? (p.status === "playing" ? "Local playlist" : p.status) : "Listen only"}
                </option>
              ))}
            </select>
          </label>
        )}
        <div className={styles.state} data-live={onAir}>
          {error
            ? "Status unavailable"
            : loading && !current
              ? "Connecting"
              : !current
                ? "No streams"
                : onAir
                  ? "On air"
                  : current.status}
          {current && !error && (
            <>
              <span>
                <Headphones size={14} /> {current.listeners ?? "—"} listening
              </span>
              {playlist?.now && <span>{since(playlist.now.since_ms)} elapsed</span>}
              {!playlist && <span>Listen only</span>}
            </>
          )}
        </div>
        <h1>
          {error
            ? "Signal lost"
            : loading && !current
              ? "Tuning in…"
              : (current?.now?.title ?? current?.name ?? "No playlists yet")}
        </h1>
        <p>{!error && playlist?.now && (playlist.now.artist ?? "Unknown artist")}</p>
        {!error && !loading && !channels.length && (
          <Link className={styles.pill} to="/playlists/$name" params={{ name: "new" }}>
            Create first playlist
          </Link>
        )}
        {current && (
          <div className={styles.buttons}>
            <button disabled={!onAir} onClick={monitor.toggle}>
              {monitor.listening ? <Square size={14} fill="currentColor" /> : <Headphones size={17} />}
              {monitor.status === "connecting" ? "Cancel" : monitor.listening ? "Stop listening" : "Listen"}
            </button>
            {playlist && (
              <button
                disabled={!onAir || !!skipping}
                onClick={() => void onSkip(playlist)}
                aria-label={`Skip for everyone on ${current.name}`}
              >
                <SkipForward size={15} />
                {skipping === current.name ? "Skipping…" : "Skip for everyone"}
              </button>
            )}
          </div>
        )}
      </section>
    </main>
  )
}
