import { useState } from "react"
import { ApiError } from "@/api"
import type { Playlist } from "@/lib/types"
import type { SceneChannel } from "@/studio/scene"
import { usePublicStreams } from "./use-public-streams"
import { useSession } from "@/session"
import { useStationQuery } from "./use-station-query"

export const BROADCAST_REFRESH_MS = 5000

export type BroadcastChannel = SceneChannel & { playlist?: Playlist }

/** Deduplicate by mount, never by display name. A live source can occupy
 * a stopped playlist's path without being controlled by that playlist. */
function broadcasts(playlists: Playlist[], streams: SceneChannel[]) {
  const mounts = new Map<string, BroadcastChannel>()
  for (const playlist of playlists) {
    if (playlist.status === "playing") mounts.set(playlist.mount, { ...playlist, playlist })
  }
  for (const stream of streams) {
    if (!mounts.has(stream.mount)) mounts.set(stream.mount, stream)
  }
  for (const playlist of playlists) {
    if (!mounts.has(playlist.mount)) mounts.set(playlist.mount, { ...playlist, playlist })
  }
  return Array.from(mounts.values())
}

export function useBroadcast() {
  const { post } = useSession()
  const {
    data: playlists,
    error,
    refresh,
  } = useStationQuery<Playlist[]>("/api/playlists", {
    intervalMs: BROADCAST_REFRESH_MS,
  })
  const { channels: streams, offline } = usePublicStreams(BROADCAST_REFRESH_MS)
  const channels = broadcasts(error ? [] : (playlists ?? []), offline ? [] : (streams ?? []))
  const loading = (!playlists && !error) || (!streams && !offline)
  const warning = error
    ? "Local playlists unavailable. Public streams are listen-only."
    : offline
      ? "Public stream list unavailable. Showing local playlists only."
      : null
  const [skipping, setSkipping] = useState<string | null>(null)
  const [skipError, setSkipError] = useState<string | null>(null)

  const onSkip = async (playlist: Playlist) => {
    if (error || skipping || playlist.status !== "playing" || !playlists?.includes(playlist)) return
    const name = playlist.name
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

  return {
    channels,
    loading,
    playlistCount: error ? null : playlists?.length,
    error: channels.length ? null : error,
    warning,
    skipError,
    skipping,
    onSkip,
  }
}

export type Broadcast = ReturnType<typeof useBroadcast>
