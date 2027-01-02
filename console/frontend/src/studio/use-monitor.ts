import { monitorHealth } from "./monitor-health"
import { useCallback, useEffect, useRef, useState } from "react"

// A fresh connection on every Listen keeps the player at the live edge.
// Disconnecting releases the listener slot even on browsers that buffer paused audio.
function connect(mount: string, volume: number, update: (status: MonitorState) => void) {
  const audio = new Audio()
  audio.volume = volume
  let closed = false
  let context: AudioContext | undefined
  const meters: AnalyserNode[] = []
  const samples = new Float32Array(1024)

  function close() {
    if (closed) return
    closed = true
    audio.pause()
    audio.removeAttribute("src")
    audio.load()
    void context?.close()
  }

  function failed() {
    if (closed) return
    close()
    update("error")
  }

  audio.onplaying = () => {
    if (!closed) update("listening")
  }
  audio.onwaiting = () => {
    if (!closed) update("connecting")
  }
  audio.onerror = audio.onended = failed
  audio.src = window.location.origin + mount
  // Attach meters only when a running context is available. Audio can play
  // natively when Web Audio is unavailable or suspended.
  if (window.AudioContext && !mount.startsWith("/api/tune/")) {
    try {
      context = new AudioContext()
    } catch {
      // Resource-limited devices can still use the native player.
    }
  }
  if (context) {
    const ctx = context
    void ctx
      .resume()
      .then(() => {
        if (closed || ctx.state !== "running") return
        const feed = ctx.createMediaElementSource(audio)
        feed.connect(ctx.destination)
        const channels = ctx.createChannelSplitter(2)
        feed.connect(channels)
        for (let i = 0; i < 2; i++) {
          const analyser = ctx.createAnalyser()
          analyser.fftSize = samples.length
          channels.connect(analyser, i)
          meters.push(analyser)
        }
      })
      .catch(() => {
        /* The browser may allow media playback but deny analysis. */
      })
  }
  void audio.play().catch(failed)
  const picker = (audio as HTMLAudioElement & { webkitShowPlaybackTargetPicker?: () => void })
    .webkitShowPlaybackTargetPicker
  return {
    chooseOutput: picker
      ? () => picker.call(audio)
      : audio.remote?.prompt
        ? () => audio.remote.prompt()
        : null,
    close,
    failed,
    position: () => audio.currentTime,
    metering: () => context?.state === "running" && meters.length === 2,
    setVolume(value: number) {
      audio.volume = value
    },
    level(channel: number) {
      const meter = meters[channel]
      if (closed || !meter || audio.paused) return 0
      meter.getFloatTimeDomainData(samples)
      let sum = 0
      for (const sample of samples) sum += sample * sample
      return Math.sqrt(sum / samples.length)
    },
  }
}

type MonitorState = "idle" | "connecting" | "listening" | "retrying" | "error"

export function useMonitor(mount: string | null, radio = false) {
  const active = useRef<ReturnType<typeof connect> | null>(null)
  const target = useRef<string | null>(null)
  const retry = useRef<ReturnType<typeof setTimeout> | undefined>(undefined)
  const [notice, setNotice] = useState<string | null>(null)
  const [status, setStatus] = useState<MonitorState>("idle")
  const [volume, changeVolume] = useState(() => {
    if (!radio) return 1
    try {
      const v = Number(localStorage.getItem("radio-volume") ?? 1)
      return v >= 0 && v <= 1 ? v : 1
    } catch {
      return 1
    }
  })
  const gain = useRef(volume)
  const level = useCallback((channel: number) => active.current?.level(channel) ?? 0, [])

  function setVolume(value: number) {
    gain.current = value
    active.current?.setVolume(value)
    changeVolume(value)
    try {
      localStorage.setItem("radio-volume", String(value))
    } catch {
      /* Session only */
    }
  }

  const stop = useCallback(() => {
    clearTimeout(retry.current)
    target.current = null
    active.current?.close()
    active.current = null
    setStatus("idle")
  }, [])

  useEffect(() => () => stop(), [stop])
  useEffect(() => {
    if (target.current && target.current !== mount) stop()
  }, [mount, stop])

  function tune(path: string) {
    stop()
    if (!path.startsWith("/") || path.startsWith("//")) {
      setStatus("error")
      return
    }
    target.current = path
    let failures = 0
    function start() {
      if (target.current !== path) return
      setStatus("connecting")
      let source = path
      if (radio && /^\/~[a-z0-9-]+$/.test(path)) {
        const params = new URLSearchParams()
        if (failures) params.set("gateway", "true")
        else {
          try {
            const region = localStorage.getItem("radio-region")
            if (region) params.set("region", region)
          } catch {
            /* Automatic selection */
          }
        }
        source = "/api/tune/" + path.slice(2) + (params.size ? "?" + params : "")
      }
      active.current = connect(source, gain.current, (state) => {
        if (state === "listening") failures = 0
        if (radio && state === "error" && failures < 4) {
          setStatus("retrying")
          retry.current = setTimeout(start, 1000 * 2 ** failures++)
        } else {
          setStatus(state)
        }
      })
    }
    start()
  }
  const listening = status === "connecting" || status === "listening" || status === "retrying"
  useEffect(() => {
    if (!listening || status === "retrying") return
    const check = monitorHealth()
    const timer = setInterval(() => {
      const feed = active.current
      if (!feed || !Number.isFinite(feed.position())) return
      const rms = feed.metering() ? Math.max(feed.level(0), feed.level(1)) : null
      const issue = check(feed.position(), rms)
      if (!radio) setNotice(issue)
      else if (issue?.includes("stalled")) feed.failed()
    }, 1000)
    return () => {
      clearInterval(timer)
      setNotice(null)
    }
  }, [listening, mount, radio, status === "retrying"])
  function toggle() {
    if (listening) stop()
    else if (mount) tune(mount)
  }
  const chooseOutput = status === "listening" ? active.current?.chooseOutput : null
  return { listening, notice, status, toggle, level, volume, setVolume, tune, stop, chooseOutput }
}
