import { useCallback, useEffect, useRef, useState } from "react"

// A fresh connection on every Listen keeps the player at the live edge.
// Disconnecting releases the listener slot even on browsers that buffer paused audio.
function connect(mount: string, update: (status: MonitorState) => void) {
  const audio = new Audio()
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
  if (window.AudioContext) {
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
  return {
    close,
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

type MonitorState = "idle" | "connecting" | "listening" | "error"

export function useMonitor(mount: string | null) {
  const active = useRef<ReturnType<typeof connect> | null>(null)
  const [status, setStatus] = useState<MonitorState>("idle")
  const [previous, setPrevious] = useState(mount)
  if (previous !== mount) {
    setPrevious(mount)
    setStatus("idle")
  }
  const level = useCallback((channel: number) => active.current?.level(channel) ?? 0, [])

  useEffect(() => {
    return () => {
      active.current?.close()
      active.current = null
    }
  }, [mount])

  const listening = status === "connecting" || status === "listening"
  function toggle() {
    if (!mount) return
    if (!mount.startsWith("/")) {
      setStatus("error")
      return
    }
    if (listening) {
      active.current?.close()
      active.current = null
      setStatus("idle")
    } else {
      setStatus("connecting")
      active.current = connect(mount, setStatus)
    }
  }

  return { listening, status, toggle, level }
}
