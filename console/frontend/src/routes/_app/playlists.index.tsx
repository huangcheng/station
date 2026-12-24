import { useEffect, useState } from "react"
import { Link, createFileRoute } from "@tanstack/react-router"
import { Plus } from "lucide-react"

import { Badge } from "@/components/ui/badge"
import { Button } from "@/components/ui/button"
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table"
import { ErrorFlash, Layout, Loading } from "@/components/shell"
import { useSession } from "@/session"
import { ApiError } from "@/api"
import type { Playlist } from "@/lib/types"

export const Route = createFileRoute("/_app/playlists/")({ component: PlaylistsPage })

/** Configure › Playlists: what plays, on which mount. */
export function PlaylistsPage() {
  const { get } = useSession()
  const [playlists, setPlaylists] = useState<Playlist[] | null>(null)
  const [error, setError] = useState<string | null>(null)

  useEffect(() => {
    void get<Playlist[]>("/api/playlists").then(setPlaylists, (e) =>
      setError(e instanceof ApiError ? e.message : "The station cannot be reached."),
    )
  }, [get])

  return (
    <Layout
      title="Playlists"
      group="Configure"
      description="What plays, and on which mount. A playlist picks tracks from the library; each one has a mount of its own."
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
        <Table flush>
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
            {playlists.map((p) => (
              <TableRow key={p.name}>
                <TableCell>
                  <Link to="/playlists/$name" params={{ name: p.name }} className="font-medium text-link underline-offset-4 hover:underline">
                    {p.name}
                  </Link>
                </TableCell>
                <TableCell className="font-mono text-xs">{p.mount}</TableCell>
                <TableCell className="text-muted-foreground">{p.order}</TableCell>
                <TableCell className="text-right tabular-nums">{p.tracks}</TableCell>
                <TableCell>
                  <Badge variant={p.status === "playing" ? "default" : "secondary"}>{p.status}</Badge>
                </TableCell>
                <TableCell className="text-right tabular-nums">{p.listeners}</TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      )}
    </Layout>
  )
}
