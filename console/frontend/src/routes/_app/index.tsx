import { useCallback, useEffect, useRef, useState } from "react"
import { createFileRoute, Link, useLocation } from "@tanstack/react-router"

import { ErrorFlash, Layout, Loading } from "@/components/shell"
import { NowPlayingCard } from "@/components/now-playing-card"
import { useSession } from "@/session"
import type { Playlist } from "@/lib/types"
import { Studio } from "@/studio/studio"
import { Radio } from "lucide-react"
import { Button } from "@/components/ui/button"
import { ApiError } from "@/api"

export const Route = createFileRoute("/_app/")({
  component: StatusPage,
})

const REFRESH_MS = 5000

/** Overview › Status: every mount, what is on it, who is listening. */
export function StatusPage() {
  const studio = useLocation({ select: (location) => location.hash === "studio" })
  const { get, post } = useSession()
  const [playlists, setPlaylists] = useState<Playlist[] | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [skipping, setSkipping] = useState<string | null>(null)

  const [skipError, setSkipError] = useState<string | null>(null)
  const generation = useRef(0)

  // A poll started before a skip must not overwrite the refreshed track.
  const load = useCallback(async () => {
    const id = ++generation.current
    try {
      const result = await get<Playlist[]>("/api/playlists")
      if (id !== generation.current) return
      setPlaylists(result)
      setError(null)
    } catch (e) {
      if (id === generation.current) setError(e instanceof ApiError ? e.message : "The station cannot be reached.")
    }
  }, [get])

  useEffect(() => {
    let stopped = false
    let timer: ReturnType<typeof setTimeout>
    const poll = async () => {
      await load()
      if (!stopped) timer = setTimeout(poll, REFRESH_MS)
    }
    void poll()
    return () => {
      stopped = true
      clearTimeout(timer)
    }
  }, [load])

  const onSkip = async (name: string) => {
    setSkipError(null)
    setSkipping(name)
    try {
      await post(`/api/playlists/${name}/skip`)
      await load()
    } catch (e) {
      setSkipError(e instanceof ApiError ? e.message : "The skip failed.")
    } finally {
      setSkipping(null)
    }
  }

  if (studio) {
    return <Studio playlists={playlists} error={error} skipError={skipError} skipping={skipping} onSkip={onSkip} />
  }

  const onAir = playlists?.filter((p) => p.status === "playing").length ?? 0
  const listeners = playlists?.reduce((n, p) => n + p.listeners, 0) ?? 0

  return (
    <Layout
      title="Status"
      group="Overview"
      description="What is on air: every playlist, the track that is playing, and who is listening."
    >
      <div>
        <Button asChild>
          <Link to="/" hash="studio" activeOptions={{ includeHash: true }}>
            <Radio aria-hidden /> Open studio
          </Link>
        </Button>
      </div>
      {skipError && !error && <ErrorFlash message={skipError} title="Could not skip track" />}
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
