import { Link } from "@tanstack/react-router"
import { useEffect, useState } from "react"
import { Heart, Headphones, Square, Volume2 } from "lucide-react"
import { useMonitor } from "@/studio/use-monitor"
import { useStudioScene } from "@/studio/use-studio-scene"
import type { SceneChannel } from "@/studio/scene"
import { channelsFromStatus } from "./channels"
import "./player.css"

function useDirectory() {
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
  return { channels, offline }
}

function readFavorites(): string[] {
  try {
    const list = JSON.parse(localStorage.getItem("radio-favorites") ?? "[]")
    return Array.isArray(list) ? list.filter((item) => typeof item === "string") : []
  } catch {
    return []
  }
}

export function RadioPlayer({ initialMount }: { initialMount?: string }) {
  const { channels, offline } = useDirectory()
  const [selected, select] = useState(initialMount)
  useEffect(() => select(initialMount), [initialMount])
  const [favorites, setFavorites] = useState(readFavorites)
  const [studio, setStudio] = useState(false)
  const [history, setHistory] = useState<string[]>([])
  const mount = selected ?? channels?.[0]?.mount
  const current = channels?.find((c) => c.mount === mount)
  const player = useMonitor(mount ?? null, true)
  const title = current?.now?.title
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
    if (player.listening && mount !== path) player.tune(path)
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
        <Link to="/console">Operator console</Link>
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
        <div className="radio-panel">
          <button className="radio-view" onClick={() => setStudio(!studio)}>
            {studio ? "Simple player" : "Open 3D studio"}
          </button>
          <div role="status">
            {offline
              ? "Station updates unavailable · Retrying"
              : !channels
                ? "Tuning in…"
                : !current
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
            {mount}{" "}
            {current && !offline && current.listeners !== null && <> · {current.listeners} listening</>}
          </p>
          <div className="radio-controls">
            <button
              disabled={!current && !player.listening}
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
              <span>{c.now?.title}</span>
            </button>
            <a href={"/listen/" + encodeURIComponent(c.name)} aria-label={"Permalink for " + c.name}>
              Permalink
            </a>
          </article>
        ))}
        {current && <Guide key={current.mount} name={current.name} />}
        {history.length > 0 && (
          <>
            <h2>Recently heard</h2>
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
  const { sceneRoot, scene, fallback, paused, setPaused } = useStudioScene({
    channel,
    level: player.level,
    onListen: player.toggle,
    onNext: next,
  })
  return (
    <>
      <div ref={sceneRoot} className="radio-canvas" tabIndex={scene ? 0 : -1} aria-label="Studio view" />
      <div className="radio-motion">
        {fallback ? (
          "3D unavailable"
        ) : !scene ? (
          "Loading studio…"
        ) : (
          <button onClick={() => setPaused(!paused)}>{paused ? "Resume motion" : "Pause motion"}</button>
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
