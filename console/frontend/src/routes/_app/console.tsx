import { createFileRoute, Link, useLocation } from "@tanstack/react-router"

import { STATUS_HASH } from "@/components/navigation"
import { ErrorFlash, Layout, Loading, Metrics } from "@/components/shell"
import { NowPlayingCard } from "@/components/now-playing-card"
import { useBroadcast, type Broadcast } from "@/hooks/use-broadcast"
import { Studio } from "@/studio/studio"
import { Radio } from "lucide-react"
import { Button } from "@/components/ui/button"

export const Route = createFileRoute("/_app/console")({
  component: StatusPage,
})

export function StatusPage() {
  const showStatus = useLocation({ select: (location) => location.hash === STATUS_HASH })
  const broadcast = useBroadcast()
  return showStatus ? <Overview {...broadcast} /> : <Studio {...broadcast} />
}

function Overview({ playlists, error, skipError, skipping, onSkip }: Broadcast) {
  const onAir = playlists?.filter((p) => p.status === "playing").length ?? 0
  const listeners = playlists?.reduce((n, p) => n + p.listeners, 0) ?? 0

  return (
    <Layout
      title="Status"
      group="Overview"
      actions={
        <Button asChild>
          <Link to="/console" hash="" activeOptions={{ includeHash: true }}>
            <Radio aria-hidden /> Open studio
          </Link>
        </Button>
      }
    >
      {skipError && !error && <ErrorFlash message={skipError} title="Could not skip track" />}
      {error && <ErrorFlash message={error} title="The station cannot be reached" />}
      {!error && playlists === null && <Loading />}
      {playlists && playlists.length === 0 && !error && (
        <p className="text-sm text-muted-foreground">
          No playlists yet.{" "}
          <Link className="text-link underline" to="/playlists/$name" params={{ name: "new" }}>
            Create your first playlist
          </Link>
        </p>
      )}
      {!error && playlists && playlists.length > 0 && (
        <>
          <Metrics
            items={[
              ["On air", onAir],
              ["Listening", listeners],
              ["Playlists", playlists.length],
            ]}
          />
          <section aria-label="Playlist broadcasts" className="console-panel console-strips divide-y">
            {playlists.map((p) => (
              <NowPlayingCard key={p.name} playlist={p} onSkip={onSkip} skipping={skipping} />
            ))}
          </section>
        </>
      )}
    </Layout>
  )
}
