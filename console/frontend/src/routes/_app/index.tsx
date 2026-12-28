import { useEffect, useState } from "react"
import { createFileRoute } from "@tanstack/react-router"

import { ErrorFlash, Layout, Loading } from "@/components/shell"
import { NowPlayingCard } from "@/components/now-playing-card"
import { useSession } from "@/session"
import type { Playlist } from "@/lib/types"
import { ApiError } from "@/api"

export const Route = createFileRoute("/_app/")({
  component: StatusPage,
})

const REFRESH_MS = 5000

/** Overview › Status: every mount, what is on it, who is listening. */
export function StatusPage() {
  const { get, post } = useSession()
  const [playlists, setPlaylists] = useState<Playlist[] | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [skipping, setSkipping] = useState<string | null>(null)

  const load = async () => {
    try {
      setPlaylists(await get<Playlist[]>("/api/playlists"))
      setError(null)
    } catch (e) {
      setError(e instanceof ApiError ? e.message : "The station cannot be reached.")
    }
  }

  useEffect(() => {
    void load()
    const t = setInterval(() => void load(), REFRESH_MS)
    return () => clearInterval(t)
  }, [])

  const onSkip = async (name: string) => {
    setSkipping(name)
    try {
      await post(`/api/playlists/${name}/skip`)
      await load()
    } catch (e) {
      setError(e instanceof ApiError ? e.message : "The skip failed.")
    } finally {
      setSkipping(null)
    }
  }

  const onAir = playlists?.filter((p) => p.status === "playing").length ?? 0
  const listeners = playlists?.reduce((n, p) => n + p.listeners, 0) ?? 0

  return (
    <Layout
      title="Status"
      group="Overview"
      description="What is on air: every playlist, the track that is playing, and who is listening."
    >
      {error && <ErrorFlash message={error} title="The station cannot be reached" />}
      {!error && playlists === null && <Loading />}
      {playlists && playlists.length === 0 && !error && (
        <p className="text-sm text-muted-foreground">No playlists yet. Create one under Configure.</p>
      )}
      {playlists && playlists.length > 0 && (
        <>
          <div className="flex flex-wrap gap-x-5 gap-y-1 text-xs text-muted-foreground">
            <span>
              <strong className="font-medium text-foreground tabular-nums">{onAir}</strong> on air
            </span>
            <span>
              <strong className="font-medium text-foreground tabular-nums">{listeners}</strong> listening
            </span>
            <span>
              <strong className="font-medium text-foreground tabular-nums">{playlists.length}</strong> playlists
            </span>
          </div>
          <div className="grid gap-4 min-[900px]:grid-cols-2">
            {playlists.map((p) => (
              <NowPlayingCard key={p.name} playlist={p} onSkip={onSkip} skipping={skipping} />
            ))}
          </div>
        </>
      )}
    </Layout>
  )
}
