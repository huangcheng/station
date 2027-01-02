import { Link } from "@tanstack/react-router"
import { useEffect, useRef, useState } from "react"
import {
  ArrowUpRight,
  AudioLines,
  Box,
  ChevronDown,
  Headphones,
  Heart,
  Link2,
  ListMusic,
  Moon,
  Pause,
  Play,
  SkipBack,
  SkipForward,
  Square,
  Volume2,
  VolumeX,
} from "lucide-react"
import { useMonitor } from "@/studio/use-monitor"
import { useStudioScene } from "@/studio/use-studio-scene"
import type { SceneChannel } from "@/studio/scene"
import { usePublicStreams } from "@/hooks/use-public-streams"
import { Landscape } from "./landscape"
import { calendarLink } from "./reminder"
import { RecentlyHeard, RecentTracks } from "./recent-tracks"
import "./player.css"

type Published = { name: string; label: string; mount: string | null; regions?: string[]; artwork?: string }
function useDirectory() {
  const [published, publish] = useState<Published[]>([])
  useEffect(() => {
    let disposed = false
    let timeout: ReturnType<typeof setTimeout>
    async function poll() {
      try {
        const response = await fetch("/api/channels", {
          credentials: "omit",
          cache: "no-store",
          signal: AbortSignal.timeout(5000),
        })
        const result = await response.json()
        if (!disposed && response.ok && Array.isArray(result))
          publish(result.filter((c) => c && /^[a-z0-9-]+$/.test(c.name)))
      } catch {
        /* Direct station playback remains available */
      }
      if (!disposed) timeout = setTimeout(poll, 5000)
    }
    void poll()
    return () => {
      disposed = true
      clearTimeout(timeout)
    }
  }, [])
  const { channels, offline } = usePublicStreams()
  const routed = published.map((c) => {
    const source = channels?.find((item) => item.mount === c.mount)
    return {
      mount: "/~" + c.name,
      name: c.label,
      listeners: source?.listeners ?? null,
      now: source?.now ?? null,
      source: c.mount,
      status: c.mount ? ("playing" as const) : ("stopped" as const),
      regions: c.regions,
      artwork: c.artwork,
    }
  })
  return { channels: routed.length ? [...routed, ...(channels ?? [])] : channels, offline }
}

function readList(key: string): string[] {
  try {
    const list = JSON.parse(localStorage.getItem(key) ?? "[]")
    return Array.isArray(list) ? list.filter((item) => typeof item === "string") : []
  } catch {
    return []
  }
}

export function RadioPlayer({ initialMount }: { initialMount?: string }) {
  const { channels, offline } = useDirectory()
  const [selected, select] = useState(initialMount)
  useEffect(() => select(initialMount), [initialMount])
  const [favorites, setFavorites] = useState(() => readList("radio-favorites"))
  const [studio, setStudio] = useState(false)
  const [deadline, setDeadline] = useState(0)
  const [region, setRegion] = useState(() => {
    try {
      return localStorage.getItem("radio-region") ?? ""
    } catch {
      return ""
    }
  })
  const [benchmark, report] = useState("")
  const [outputError, setOutputError] = useState(false)
  const [testing, test] = useState(false)
  function prefer(value: string) {
    setRegion(value)
    try {
      localStorage.setItem("radio-region", value)
    } catch {
      /* Session only */
    }
  }
  async function compare(name: string) {
    test(true)
    report("Comparing available regions…")
    try {
      const response = await fetch("/api/regions/" + encodeURIComponent(name), {
        credentials: "omit",
        signal: AbortSignal.timeout(5000),
      })
      const edges: { region: string; origin: string }[] = await response.json()
      const results = await Promise.all(
        edges.map(async (edge) => {
          try {
            const url = new URL(edge.origin)
            if (url.protocol !== "https:" || url.origin !== edge.origin) return null
            const start = performance.now()
            const result = await fetch(url.origin + "/status-json.xsl", {
              cache: "no-store",
              redirect: "error",
              credentials: "omit",
              referrerPolicy: "no-referrer",
              signal: AbortSignal.timeout(4000),
            })
            if (!result.ok || !(await result.json()).icestats) return null
            return { region: edge.region, ms: Math.round(performance.now() - start) }
          } catch {
            return null
          }
        }),
      )
      const best = results.filter((r) => r !== null).sort((a, b) => a.ms - b.ms)[0]
      if (!best) throw new Error()
      prefer(best.region)
      report(best.region + " · " + best.ms + " ms · Selected for next listen")
    } catch {
      report("Region timing unavailable. Your preference is unchanged.")
    } finally {
      test(false)
    }
  }
  const mount = selected ?? channels?.find((c) => c.source !== null)?.mount ?? channels?.[0]?.mount
  const current = channels?.find((c) => c.mount === mount)
  const player = useMonitor(mount ?? null, true)
  useEffect(() => setOutputError(false), [selected, player.listening])
  const title = current?.now?.title
  const previousVolume = useRef(player.volume || 1)
  const lastSource = useRef<{ path?: string; source?: string | null }>({})
  useEffect(() => {
    const last = lastSource.current
    lastSource.current = { path: mount, source: current?.source }
    if (!mount || !player.listening || last.path !== mount || last.source === current?.source) return
    if (current?.source) player.tune(mount)
    else if (last.source && current?.source === null) player.stop()
  }, [mount, current?.source, player.listening])
  useEffect(() => {
    if (!deadline) return
    const check = () => {
      if (Date.now() >= deadline) {
        player.stop()
        setDeadline(0)
      }
    }
    const timer = setTimeout(check, Math.max(deadline - Date.now(), 0))
    document.addEventListener("visibilitychange", check)
    return () => {
      clearTimeout(timer)
      document.removeEventListener("visibilitychange", check)
    }
  }, [deadline, player.stop])
  useEffect(() => {
    if (!("mediaSession" in navigator) || !current || !selected) return
    const session = navigator.mediaSession
    if (typeof MediaMetadata !== "undefined")
      session.metadata = new MediaMetadata({
        title: title ?? current.name,
        artist: "Station FM",
      })
    session.playbackState = player.listening ? "playing" : "paused"
    const actions: [MediaSessionAction, () => void][] = [
      [
        "play",
        () => {
          if (!player.listening) player.toggle()
        },
      ],
      [
        "pause",
        () => {
          if (player.listening) player.toggle()
        },
      ],
      ["nexttrack", () => step(1)],
      ["previoustrack", () => step(-1)],
    ]
    const installed: MediaSessionAction[] = []
    for (const [action, handler] of actions) {
      try {
        session.setActionHandler(action, handler)
        installed.push(action)
      } catch {
        /* Unsupported control */
      }
    }
    return () => {
      session.metadata = null
      session.playbackState = "none"
      installed.forEach((action) => session.setActionHandler(action, null))
    }
  })
  function favorite(path: string) {
    const next = favorites.includes(path) ? favorites.filter((m) => m !== path) : [...favorites, path]
    setFavorites(next)
    try {
      localStorage.setItem("radio-favorites", JSON.stringify(next))
    } catch {
      /* Session only */
    }
  }
  function choose(path: string) {
    select(path)
    if (player.listening && mount !== path) {
      if (channels?.find((c) => c.mount === path)?.source === null) player.stop()
      else player.tune(path)
    }
  }
  const list = [...(channels ?? [])].sort(
    (a, b) => Number(favorites.includes(b.mount)) - Number(favorites.includes(a.mount)),
  )
  const playable = list.filter((c) => c.source !== null)
  function step(delta: number) {
    const index = playable.findIndex((c) => c.mount === mount)
    if (!playable.length) return
    const next =
      index < 0 ? (delta > 0 ? 0 : playable.length - 1) : (index + delta + playable.length) % playable.length
    choose(playable[next].mount)
  }
  const canStep = playable.some((c) => c.mount !== mount)
  const available = current && current.source !== null
  function togglePlayback() {
    if (!player.listening) {
      if (!available) return
      select(current.mount)
    }
    player.toggle()
  }
  function mute() {
    if (player.volume) previousVolume.current = player.volume
    player.setVolume(player.volume ? 0 : previousVolume.current)
  }
  return (
    <main className="radio-home">
      <title>
        {player.status === "listening" && title ? title + " · Station FM" : "Station FM · Live radio"}
      </title>
      <header className="radio-header">
        <strong>
          <img src="/favicon.svg" alt="" width="34" height="34" /> Station FM
        </strong>
        <nav aria-label="Station">
          <Link to="/availability">Availability</Link>
          <Link to="/console" aria-label="Operator console">
            Console <ArrowUpRight size={15} aria-hidden />
          </Link>
        </nav>
      </header>
      <section aria-label="Radio player" className="radio-deck" data-studio={studio}>
        {studio ? (
          <RadioScene
            player={player}
            channel={offline ? null : (current ?? null)}
            next={() => step(1)}
            listen={togglePlayback}
          />
        ) : (
          <div className="radio-art">
            <Landscape />
            {current?.artwork && <img alt="" src={current.artwork} className="radio-cover" />}
          </div>
        )}
        <div className="radio-panel">
          <div className="radio-track">
            <div className="radio-meta">
              <span role="status" data-live={!!available && !offline && player.status !== "error"}>
                {offline
                  ? "Station updates unavailable · Retrying"
                  : !channels
                    ? "Tuning in…"
                    : !current || current.source === null
                      ? "Channel offline"
                      : player.status === "error"
                        ? "Playback stopped · Try again"
                        : player.status === "connecting"
                          ? "Connecting…"
                          : player.status === "retrying"
                            ? "Reconnecting…"
                            : player.listening
                              ? "Listening"
                              : "On air"}
              </span>

              {current && <strong>{current.name}</strong>}
              {current && !offline && current.listeners !== null && (
                <span className="radio-listeners">
                  <Headphones size={14} aria-hidden />
                  {current.listeners} listening
                </span>
              )}
            </div>
            <h1>{current ? (title ?? current.name) : (mount ?? "Station Radio")}</h1>
          </div>
          <div className="radio-controls">
            <button
              disabled={!canStep}
              onClick={() => step(-1)}
              aria-label="Previous channel"
              title="Previous channel"
            >
              <SkipBack size={18} fill="currentColor" />
            </button>
            <button
              className="radio-listen"
              disabled={!available && !player.listening}
              onClick={togglePlayback}
            >
              {player.listening ? (
                <>
                  <Square size={15} fill="currentColor" />
                  Stop
                </>
              ) : (
                <>
                  <Play size={16} fill="currentColor" />
                  Listen
                </>
              )}
            </button>
            <button
              disabled={!canStep}
              onClick={() => step(1)}
              aria-label="Next channel"
              title="Next channel"
            >
              <SkipForward size={18} fill="currentColor" />
            </button>
            <div className="radio-volume">
              <button onClick={mute} aria-label={player.volume ? "Mute" : "Unmute"}>
                {player.volume ? <Volume2 size={19} /> : <VolumeX size={19} />}
              </button>
              <input
                type="range"
                min="0"
                max="1"
                step="0.01"
                aria-label="Volume"
                aria-valuetext={Math.round(player.volume * 100) + "%"}
                value={player.volume}
                onChange={(e) => player.setVolume(Number(e.target.value))}
              />
            </div>
          </div>
        </div>
        <button className="radio-view" onClick={() => setStudio(!studio)}>
          {studio ? (
            <>
              <ListMusic size={17} />
              Simple player
            </>
          ) : (
            <>
              <Box size={17} />
              Open 3D studio
            </>
          )}
        </button>
      </section>
      {player.chooseOutput && (
        <div className="radio-options">
          <button
            className="text-link"
            onClick={async () => {
              setOutputError(false)
              try {
                await player.chooseOutput?.()
              } catch (error) {
                if (!(error instanceof DOMException && error.name === "NotAllowedError")) setOutputError(true)
              }
            }}
          >
            Choose playback device
          </button>
          {outputError && <small role="status">No playback device available.</small>}
        </div>
      )}
      {!!current?.regions?.length && (
        <div className="radio-options">
          <label>
            Region on next listen
            <select
              value={region}
              disabled={testing}
              onChange={(e) => {
                prefer(e.target.value)
                report("")
              }}
            >
              <option value="">Automatic</option>
              {current.regions.map((r) => (
                <option key={r}>{r}</option>
              ))}
            </select>
          </label>
          <button
            disabled={testing}
            className="text-link"
            onClick={() => void compare(current.mount.slice(2))}
          >
            Compare regional servers
          </button>
          <small aria-live="polite">
            {benchmark || "Contacts public stream servers to measure response time."}
          </small>
        </div>
      )}

      <section className="radio-list" aria-labelledby="channels-heading">
        <div className="radio-directory">
          <h2 id="channels-heading">Channels {channels && <span>{channels.length}</span>}</h2>
          <label className="radio-timer">
            <Moon size={16} aria-hidden />
            Sleep timer
            <select
              aria-label="Sleep timer"
              value={deadline ? "active" : "0"}
              onChange={(e) => setDeadline(+e.target.value ? Date.now() + Number(e.target.value) * 60000 : 0)}
            >
              <option value="0">Off</option>
              {deadline > 0 && (
                <option value="active">
                  Until{" "}
                  {new Date(deadline).toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit" })}
                </option>
              )}
              {[15, 30, 45, 60, 90].map((m) => (
                <option key={m} value={m}>
                  {m} minutes
                </option>
              ))}
            </select>
            <ChevronDown size={15} aria-hidden />
          </label>
        </div>
        {channels?.length === 0 && <p>No channels are connected.</p>}
        {list.map((c, index) => (
          <article key={c.mount} data-current={mount === c.mount}>
            <button
              className="radio-choice"
              aria-pressed={mount === c.mount}
              aria-label={[c.name, c.source === null ? "Offline" : c.now?.title].filter(Boolean).join(" ")}
              onClick={() => choose(c.mount)}
            >
              <span className="radio-number" aria-hidden="true">
                {mount === c.mount ? <AudioLines size={19} /> : String(index + 1).padStart(2, "0")}
              </span>
              <strong>{c.name}</strong>
              <span className="radio-title">
                {c.source === null ? "Offline" : (c.now?.title ?? "No track information")}
              </span>
            </button>
            <span className="radio-audience" title="Listeners">
              <Headphones size={15} aria-hidden />
              {offline ? "—" : (c.listeners ?? "—")}
              <span className="sr-only"> listeners</span>
            </span>
            <button
              className="radio-like"
              aria-label={"Favorite " + c.name}
              title={favorites.includes(c.mount) ? "Remove from favorites" : "Add to favorites"}
              aria-pressed={favorites.includes(c.mount)}
              onClick={() => favorite(c.mount)}
            >
              <Heart size={17} />
            </button>
            <a
              href={"/listen/" + encodeURIComponent(c.mount.slice(1))}
              title={"Permalink for " + c.name}
              aria-label={"Permalink for " + c.name}
            >
              <Link2 size={18} />
            </a>
          </article>
        ))}
        {current && (
          <Guide
            key={current.mount + current.source}
            channel={current.mount.slice(1)}
            name={current.source?.slice(1) ?? current.name}
          />
        )}
      </section>
      <RecentlyHeard
        title={player.status === "listening" && !offline ? title : undefined}
        channel={current?.name}
      />
    </main>
  )
}

function RadioScene({
  channel,
  player,
  listen,
  next,
}: {
  channel: SceneChannel | null
  player: ReturnType<typeof useMonitor>
  listen(): void
  next(): void
}) {
  const [room, setRoom] = useState("Walnut")
  const { sceneRoot, scene, fallback, paused, setPaused, light, changeLight, locationFailed } =
    useStudioScene({
      channel,
      level: player.level,
      onListen: listen,
      onNext: next,
    })
  useEffect(() => scene?.setRoom(room), [scene, room])
  return (
    <>
      <div
        ref={sceneRoot}
        className="radio-canvas"
        data-fallback={fallback}
        tabIndex={scene ? 0 : -1}
        aria-label="Studio view"
      />
      <div className="radio-motion">
        {locationFailed && <span role="status">Location unavailable. Using local time.</span>}
        {fallback ? (
          "3D unavailable"
        ) : !scene ? (
          "Loading studio…"
        ) : (
          <>
            <select aria-label="Studio finish" value={room} onChange={(e) => setRoom(e.target.value)}>
              {["Walnut", "Indigo", "Clay"].map((r) => (
                <option key={r}>{r}</option>
              ))}
            </select>
            <select aria-label="Studio lighting" value={light} onChange={(e) => changeLight(e.target.value)}>
              <option value="clock">Local time</option>
              <option value="solar">Use location</option>
              {["Morning", "Noon", "Afternoon", "Evening", "Night"].map((r) => (
                <option key={r}>{r}</option>
              ))}
            </select>
            <button onClick={() => setPaused(!paused)}>
              {paused ? <Play size={15} aria-hidden /> : <Pause size={15} aria-hidden />}
              <span>{paused ? "Resume motion" : "Pause motion"}</span>
            </button>
          </>
        )}
      </div>
    </>
  )
}

type ProgramGuide = {
  date: string
  timezone: string
  programs: { start: string; label: string; at?: number }[]
  recent: { at: number; title: string }[]
}
function Guide({ name, channel }: { name: string; channel: string }) {
  const [open, setOpen] = useState(false)
  const [data, setData] = useState<ProgramGuide | null>(null)
  const [failed, setFailed] = useState(false)
  useEffect(() => {
    if (!open) return
    const controller = new AbortController()
    async function load() {
      try {
        const res = await fetch("/api/radio/" + encodeURIComponent(name), {
          credentials: "omit",
          signal: controller.signal,
          cache: "no-store",
        })
        if (!res.ok) throw new Error()
        const item = await res.json()
        if (!Array.isArray(item.programs) || !Array.isArray(item.recent)) throw new Error()
        setData(item)
        setFailed(false)
      } catch {
        if (!controller.signal.aborted) setFailed(true)
      }
    }
    void load()
    const timer = setInterval(load, 60000)
    return () => {
      controller.abort()
      clearInterval(timer)
    }
  }, [open, name])
  return (
    <details className="radio-guide" onToggle={(e) => setOpen(e.currentTarget.open)}>
      <summary>
        <ListMusic size={18} aria-hidden />
        Program guide · {name}
        <ChevronDown size={17} aria-hidden />
      </summary>
      {failed ? (
        <p>Guide unavailable.</p>
      ) : !data ? (
        <p>Loading…</p>
      ) : (
        <>
          <h2>
            {data.date} · {data.timezone}
          </h2>
          {!data.programs.length && <p>No schedule published.</p>}
          {data.programs.map((p) => (
            <p key={p.start} className="flex flex-wrap justify-between gap-2 py-1">
              <span>
                {p.start} · {p.label}
              </span>
              {p.at != null && p.at * 1000 > Date.now() && (
                <a
                  className="text-sm text-link underline"
                  download="station.ics"
                  href={calendarLink(channel, p.label, p.at)}
                  aria-label={"Add " + p.label + " to calendar"}
                >
                  Add to calendar
                </a>
              )}
            </p>
          ))}
          {!!data.recent.length && (
            <>
              <h2>Recently on air · your time</h2>
              <RecentTracks tracks={data.recent} />
            </>
          )}
        </>
      )}
    </details>
  )
}
