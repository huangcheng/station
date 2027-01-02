import { useState } from "react"
import { createFileRoute, Link, useLocation } from "@tanstack/react-router"

import { STATUS_HASH } from "@/components/navigation"
import { ErrorFlash, Layout, Loading, Metrics } from "@/components/shell"
import { NowPlayingCard } from "@/components/now-playing-card"
import { useBroadcast, type Broadcast } from "@/hooks/use-broadcast"
import { Studio } from "@/studio/studio"
import { Headphones, ListMusic, Radio, RadioTower } from "lucide-react"
import { Button } from "@/components/ui/button"

export const Route = createFileRoute("/_app/console")({
  component: StatusPage,
})

export function StatusPage() {
  const showStatus = useLocation({ select: (location) => location.hash === STATUS_HASH })
  const broadcast = useBroadcast()
  return showStatus ? <Overview {...broadcast} /> : <Studio {...broadcast} />
}

function Overview({
  channels,
  loading,
  playlistCount,
  error,
  warning,
  skipError,
  skipping,
  onSkip,
}: Broadcast) {
  const [filter, setFilter] = useState("All")
  const visible = channels.filter(
    (c) => filter === "All" || (c.status === "playing") === (filter === "On air"),
  )
  const live = channels.filter((channel) => channel.status === "playing")
  const listeners = live.reduce<number | null>(
    (sum, channel) => (sum == null || channel.listeners == null ? null : sum + channel.listeners),
    0,
  )

  const studioLink = (
    <Button asChild size="sm">
      <Link to="/console" hash="" activeOptions={{ includeHash: true }}>
        <Radio aria-hidden /> Open studio
      </Link>
    </Button>
  )

  return (
    <Layout title="Status" actions={channels.length ? undefined : studioLink}>
      {skipError && !error && <ErrorFlash message={skipError} title="Could not skip track" />}
      {error && <ErrorFlash message={error} title="The station cannot be reached" />}
      {warning && !error && (
        <p role="status" className="text-sm text-warning">
          {warning}
        </p>
      )}
      {!error && loading && !channels.length && <Loading />}
      {!channels.length && !loading && !error && (
        <p className="text-sm text-muted-foreground">
          No playlists yet.{" "}
          <Link className="text-link underline" to="/playlists/$name" params={{ name: "new" }}>
            Create your first playlist
          </Link>
        </p>
      )}
      {channels.length > 0 && (
        <>
          <Metrics
            items={[
              ["On air", loading || warning ? "—" : live.length, RadioTower],
              ["Listening", loading || warning ? "—" : (listeners ?? "—"), Headphones],
              ["Local playlists", playlistCount ?? "—", ListMusic],
            ]}
          />
          <div className="flex flex-wrap items-center justify-between gap-2">
            <div className="console-segments" role="group" aria-label="Channel filter">
              {["All", "On air", "Off air"].map((label) => (
                <Button
                  key={label}
                  size="sm"
                  variant="ghost"
                  aria-pressed={filter === label}
                  onClick={() => setFilter(label)}
                >
                  {label}
                </Button>
              ))}
            </div>
            {studioLink}
          </div>
          <section aria-label="Broadcasts" className="console-panel console-strips divide-y">
            <header className="channel-labels">
              <span>Channel</span>
              <span>Now playing</span>
              <span>Listeners</span>
            </header>
            {!visible.length && <p className="p-4 text-muted-foreground">No channels match this filter.</p>}
            {visible.map((p) => (
              <NowPlayingCard key={p.mount} channel={p} onSkip={onSkip} skipping={skipping} />
            ))}
          </section>
        </>
      )}
    </Layout>
  )
}
