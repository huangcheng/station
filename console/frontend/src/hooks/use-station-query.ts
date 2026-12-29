import { useCallback, useEffect, useRef, useState } from "react"
import { ApiError } from "@/api"
import { useSession } from "@/session"

interface QueryOptions {
  intervalMs?: number
  paused?: boolean
  pauseWhenHidden?: boolean
}

/** Read once or poll after each response. Keep the previous result during refresh. */
export function useStationQuery<T>(
  path: string,
  { intervalMs, paused = false, pauseWhenHidden = false }: QueryOptions = {},
) {
  const { get } = useSession()
  const [data, setData] = useState<T | null>(null)
  const [error, setError] = useState<string | null>(null)
  const generation = useRef(0)

  const refresh = useCallback(async () => {
    // A slow poll must never overwrite a newer response or a post-skip refresh.
    const id = ++generation.current
    try {
      const result = await get<T>(path)
      if (id !== generation.current) return
      setData(result)
      setError(null)
    } catch (e) {
      if (id !== generation.current) return
      setError(e instanceof ApiError ? e.message : "The station cannot be reached.")
    }
  }, [get, path])

  useEffect(() => {
    if (paused) return
    let stopped = false
    let timer: ReturnType<typeof setTimeout> | undefined
    async function poll() {
      if (!pauseWhenHidden || !document.hidden) await refresh()
      if (!stopped && intervalMs) timer = setTimeout(poll, intervalMs)
    }
    void poll()
    return () => {
      stopped = true
      generation.current++
      clearTimeout(timer)
    }
  }, [refresh, intervalMs, paused, pauseWhenHidden])

  return { data, error, refresh }
}
