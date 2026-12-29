import { Link } from "@tanstack/react-router"
import { useEffect, useRef, useState } from "react"
import { Heart, Headphones, Square, Volume2 } from "lucide-react"
import { useMonitor } from "@/studio/use-monitor"
import { useStudioScene } from "@/studio/use-studio-scene"
import type { SceneChannel } from "@/studio/scene"
import { channelsFromStatus } from "./channels"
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
  const [channels, setChannels] = useState<SceneChannel[] | null>(null)
  const [offline, setOffline] = useState(false)
  useEffect(() => {
    const controller = new AbortController()
    let timer: ReturnType<typeof setTimeout>
    async function load() {
      try {
        const response = await fetch("/status-json.xsl", {
          credentials: "omit",
          cache: "no-store",
          signal: AbortSignal.any([controller.signal, AbortSignal.timeout(10000)]),
        })
        if (!response.ok) throw new Error()
        const result = channelsFromStatus(await response.json())
        if (controller.signal.aborted) return
        setChannels(result)
        setOffline(false)
      } catch {
        if (controller.signal.aborted) return
        setOffline(true)
      }
      timer = setTimeout(load, 10000)
    }
    void load()
    return () => {
      controller.abort()
      clearTimeout(timer)
    }
  }, [])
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
  const [history, setHistory] = useState<string[]>(() => readList("radio-history"))
  const [deadline, setDeadline] = useState(0)
  const [region, setRegion] = useState(() => {
    try {
      return localStorage.getItem("radio-region") ?? ""
    } catch {
      return ""
    }
  })
  const [benchmark, report] = useState("")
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
  const mount = selected ?? channels?.[0]?.mount
  const current = channels?.find((c) => c.mount === mount)
  const player = useMonitor(mount ?? null, true)
  const title = current?.now?.title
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
    try {
      localStorage.setItem("radio-history", JSON.stringify(history))
    } catch {
      /* Session only */
    }
  }, [history])
  useEffect(() => {
    if (!("mediaSession" in navigator) || !current || !selected) return
    const session = navigator.mediaSession
    if (typeof MediaMetadata !== "undefined")
      session.metadata = new MediaMetadata({
        title: title ?? current.name,
        artist: "Station FM",
      })
    session.playbackState = player.listening ? "playing" : "paused"
    function step(delta: number) {
      const index = list.indexOf(current!)
      if (list.length > 1) choose(list[(index + delta + list.length) % list.length].mount)
    }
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
  useEffect(() => {
    if (title && player.status === "listening") {
      setHistory((old) => [title, ...old.filter((item) => item !== title)].slice(0, 6))
    }
  }, [title, player.status])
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
  return (
    <main className="radio-home">
      <header>
        <strong>
          <img src="/favicon.svg" alt="" width="32" height="32" /> Station FM
        </strong>
        <nav className="flex flex-wrap justify-end gap-3">
          <Link to="/availability">Availability</Link>
          <Link to="/console">Operator console</Link>
        </nav>
      </header>
      <section className="radio-deck">
        {studio && (
          <RadioScene
            player={player}
            channel={offline ? null : (current ?? null)}
            next={() => {
              if (current && list.length) choose(list[(list.indexOf(current) + 1) % list.length].mount)
            }}
          />
        )}
        {current?.artwork && !studio && <img alt="" src={current.artwork} className="radio-cover" />}
        <div className="radio-panel">
          <button className="radio-view" onClick={() => setStudio(!studio)}>
            {studio ? "Simple player" : "Open 3D studio"}
          </button>
          <div role="status">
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
          </div>
          <h1>{current ? (title ?? current.name) : (mount ?? "Station Radio")}</h1>
          <p>
            {current?.source !== undefined ? current.name : mount}{" "}
            {current && !offline && current.listeners !== null && <> · {current.listeners} listening</>}
          </p>
          <div className="radio-controls">
            <button
              disabled={(!current || current.source === null) && !player.listening}
              onClick={() => {
                if (player.listening) player.toggle()
                else if (current) {
                  select(current.mount)
                  player.toggle()
                }
              }}
            >
              {player.listening ? (
                <>
                  <Square />
                  Stop
                </>
              ) : (
                <>
                  <Headphones />
                  Listen
                </>
              )}
            </button>
            <Volume2 />
            <input
              type="range"
              min="0"
              max="1"
              step="0.01"
              aria-label="Volume"
              value={player.volume}
              onChange={(e) => player.setVolume(Number(e.target.value))}
            />
          </div>
        </div>
      </section>
      <section className="radio-list">
        <div className="radio-options">
          <label>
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
          </label>
          {!!current?.regions?.length && (
            <>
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
            </>
          )}
        </div>
        <h2>Channels</h2>
        {channels?.length === 0 && <p>No channels are connected.</p>}
        {list.map((c) => (
          <article key={c.mount} data-current={mount === c.mount}>
            <button
              aria-label={"Favorite " + c.name}
              aria-pressed={favorites.includes(c.mount)}
              onClick={() => favorite(c.mount)}
            >
              <Heart />
            </button>
            <button
              aria-label={[c.name, c.now?.title].filter(Boolean).join(" ")}
              onClick={() => choose(c.mount)}
            >
              <strong>{c.name}</strong>
              <span>{c.source === null ? "Offline" : c.now?.title}</span>
            </button>
            <a
              href={"/listen/" + encodeURIComponent(c.mount.slice(1))}
              aria-label={"Permalink for " + c.name}
            >
              Permalink
            </a>
          </article>
        ))}
        {current && <Guide key={current.mount} name={current.source?.slice(1) ?? current.name} />}
        {history.length > 0 && (
          <>
            <h2>Recently heard</h2>
            <button className="text-sm text-link" onClick={() => setHistory([])}>
              Clear history
            </button>
            {history.map((item) => (
              <p key={item}>{item}</p>
            ))}
          </>
        )}
      </section>
    </main>
  )
}

function RadioScene({
  channel,
  player,
  next,
}: {
  channel: SceneChannel | null
  player: ReturnType<typeof useMonitor>
  next(): void
}) {
  const [room, setRoom] = useState("Walnut")
  const { sceneRoot, scene, fallback, paused, setPaused, light, changeLight } = useStudioScene({
    channel,
    level: player.level,
    onListen: player.toggle,
    onNext: next,
  })
  useEffect(() => scene?.setRoom(room), [scene, room])
  return (
    <>
      <div ref={sceneRoot} className="radio-canvas" tabIndex={scene ? 0 : -1} aria-label="Studio view" />
      <div className="radio-motion">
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
            <button onClick={() => setPaused(!paused)}>{paused ? "Resume motion" : "Pause motion"}</button>
          </>
        )}
      </div>
    </>
  )
}

type ProgramGuide = {
  date: string
  timezone: string
  programs: { start: string; label: string }[]
  recent: { at: number; title: string }[]
}
function Guide({ name }: { name: string }) {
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
    <details className="mt-6 border-t py-4" onToggle={(e) => setOpen(e.currentTarget.open)}>
      <summary className="cursor-pointer">Program guide · {name}</summary>
      {failed ? (
        <p>Guide unavailable.</p>
      ) : !data ? (
        <p>Loading…</p>
      ) : !data.programs.length ? (
        <p>No schedule published.</p>
      ) : (
        <>
          <h2>
            {data.date} · {data.timezone}
          </h2>
          {data.programs.map((p) => (
            <p key={p.start}>
              {p.start} · {p.label}
            </p>
          ))}
          {!!data.recent.length && <h2>Recently on air · your time</h2>}
          {data.recent.map((r) => (
            <p key={r.at}>
              {new Date(r.at * 1000).toLocaleTimeString()} · {r.title}
            </p>
          ))}
        </>
      )}
    </details>
  )
}
