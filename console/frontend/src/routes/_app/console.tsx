import { createFileRoute, Link, useLocation } from "@tanstack/react-router"

import { STATUS_HASH } from "@/components/navigation"
import { ErrorFlash, Layout, Loading } from "@/components/shell"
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
      description="Live channels and listener counts refresh every five seconds."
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
        <p className="text-sm text-muted-foreground">No playlists yet. <Link className="text-link underline" to="/playlists/$name" params={{ name: "new" }}>Create your first playlist</Link></p>
      )}
      {!error && playlists && playlists.length > 0 && (
        <>
          <dl className="studio-cover grid grid-cols-3 divide-x divide-white/20 rounded-2xl py-5 text-white">
            {[
              { label: "On air", value: onAir },
              { label: "Listening", value: listeners },
              { label: "Playlists", value: playlists.length },
            ].map(({ label, value }) => (
              <div key={label} className="flex flex-col-reverse gap-1 px-3 sm:px-7">
                <dt className="text-xs font-medium text-white/85">{label}</dt>
                <dd className="text-2xl font-medium tabular-nums sm:text-3xl">{value}</dd>
              </div>
            ))}
          </dl>
          <div className="grid gap-4 min-[1090px]:grid-cols-2">
            {playlists.map((p) => (
              <NowPlayingCard key={p.name} playlist={p} onSkip={onSkip} skipping={skipping} />
            ))}
          </div>
        </>
      )}
    </Layout>
  )
}
