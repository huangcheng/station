import { useState } from "react"
import { ApiError } from "@/api"
import type { Playlist } from "@/lib/types"
import { useSession } from "@/session"
import { useStationQuery } from "./use-station-query"

export const BROADCAST_REFRESH_MS = 5000

/** The studio and overview share one poll and one pending broadcast action. */
export function useBroadcast() {
  const { post } = useSession()
  const { data: playlists, error, refresh } = useStationQuery<Playlist[]>("/api/playlists", {
    intervalMs: BROADCAST_REFRESH_MS,
  })
  const [skipping, setSkipping] = useState<string | null>(null)
  const [skipError, setSkipError] = useState<string | null>(null)

  const onSkip = async (name: string) => {
    setSkipError(null)
    setSkipping(name)
    try {
      await post(`/api/playlists/${name}/skip`)
      await refresh()
    } catch (e) {
      setSkipError(e instanceof ApiError ? e.message : "The skip failed.")
    } finally {
      setSkipping(null)
    }
  }

  return { playlists, error, skipError, skipping, onSkip }
}

export type Broadcast = ReturnType<typeof useBroadcast>
