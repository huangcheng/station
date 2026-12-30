import { useEffect, useState } from "react"
import type { SceneChannel } from "@/studio/scene"
import { channelsFromStatus } from "@/radio/channels"

/** Icecast's public mount list is independent of operator sessions and local playout. */
export function usePublicStreams(intervalMs = 10000) {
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
      timer = setTimeout(load, intervalMs)
    }
    void load()
    return () => {
      controller.abort()
      clearTimeout(timer)
    }
  }, [intervalMs])
  return { channels, offline }
}
