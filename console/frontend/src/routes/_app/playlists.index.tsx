import { useState } from "react"
import { Link, createFileRoute } from "@tanstack/react-router"
import { Plus } from "lucide-react"

import { Input } from "@/components/ui/input"
import { StateBadge } from "@/components/state-badge"
import { Button } from "@/components/ui/button"
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table"
import { ErrorFlash, Layout, Loading } from "@/components/shell"
import { useStationQuery } from "@/hooks/use-station-query"
import type { Playlist } from "@/lib/types"

export const Route = createFileRoute("/_app/playlists/")({ component: PlaylistsPage })

/** Configure › Playlists: what plays, on which mount. */
export function PlaylistsPage() {
  const { data: playlists, error } = useStationQuery<Playlist[]>("/api/playlists")
  const [search, setSearch] = useState("")
  const query = search.trim().toLowerCase()
  const matches = playlists?.filter(({ name, mount }) =>
    name.toLowerCase().includes(query) || mount.toLowerCase().includes(query),
  ) ?? []

  return (
    <Layout
      title="Playlists"
      group="Configure"
      description="Select a playlist to edit its tracks and playback order."
      actions={
        <Button asChild>
          <Link to="/playlists/$name" params={{ name: "new" }}>
            <Plus className="size-4" aria-hidden /> New playlist
          </Link>
        </Button>
      }
    >
      {error && <ErrorFlash message={error} />}
      {!error && playlists === null && <Loading />}
      {playlists && playlists.length === 0 && (
        <p className="text-sm text-muted-foreground">
          No playlists yet.{" "}
          <Link to="/playlists/$name" params={{ name: "new" }} className="text-link underline underline-offset-4">
            Create the first one
          </Link>
          .
        </p>
      )}
      {playlists && playlists.length > 0 && (
        <div className="flex flex-wrap items-center gap-3">
          <Input className="max-w-sm" type="search" aria-label="Search playlists" placeholder="Search by playlist or mount"
            value={search} onChange={(event) => setSearch(event.target.value)} />
          <span role="status" className="text-xs text-muted-foreground tabular-nums">
            {matches.length} of {playlists.length} playlists
          </span>
          {search && <Button variant="outline" size="sm" onClick={() => setSearch("")}>Clear search</Button>}
        </div>
      )}
      {playlists && playlists.length > 0 && !matches.length && (
        <p className="rounded-xl border bg-card p-6 text-sm">No playlists match your search.</p>
      )}
      {matches.length > 0 && (
        <Table flush className="records channels">
          <TableHeader>
            <TableRow>
              <TableHead>Playlist</TableHead>
              <TableHead>Mount</TableHead>
              <TableHead>Order</TableHead>
              <TableHead className="text-right">Tracks</TableHead>
              <TableHead>State</TableHead>
              <TableHead className="text-right">Listeners</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {matches.map((p) => (
              <TableRow key={p.name}>
                <TableCell>
                  <Link to="/playlists/$name" params={{ name: p.name }} className="font-medium text-link underline-offset-4 hover:underline">
                    {p.name}
                  </Link>
                </TableCell>
                <TableCell className="font-mono text-xs">{p.mount}</TableCell>
                <TableCell data-label="Order" className="text-muted-foreground">{p.order}</TableCell>
                <TableCell data-label="Tracks" className="text-right tabular-nums">{p.tracks}</TableCell>
                <TableCell>
                  <StateBadge status={p.status} />
                </TableCell>
                <TableCell data-label="Listeners" className="text-right tabular-nums">{p.listeners}</TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      )}
    </Layout>
  )
}
