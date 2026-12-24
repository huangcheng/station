import { SkipForward } from "lucide-react"

import { Badge } from "@/components/ui/badge"
import { Button } from "@/components/ui/button"
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table"
import { since } from "@/lib/format"
import type { Playlist, PlaylistStatus } from "@/lib/types"

const STATUS_LABEL: Record<PlaylistStatus, string> = {
  playing: "playing",
  stopped: "not connected",
  empty: "nothing to play",
}

export function StatusTable({
  playlists,
  onSkip,
  skipping,
}: {
  playlists: Playlist[]
  onSkip: (name: string) => void
  skipping: string | null
}) {
  return (
    <Table flush>
      <TableHeader>
        <TableRow>
          <TableHead>Mount</TableHead>
          <TableHead>Playlist</TableHead>
          <TableHead className="w-full">Now playing</TableHead>
          <TableHead className="text-right">Listeners</TableHead>
          <TableHead>State</TableHead>
          <TableHead className="w-0" />
        </TableRow>
      </TableHeader>
      <TableBody>
        {playlists.map((p) => (
          <TableRow key={p.name}>
            <TableCell className="font-mono text-xs">{p.mount}</TableCell>
            <TableCell className="font-medium">{p.name}</TableCell>
            <TableCell>
              {p.now ? (
                <div className="flex min-w-0 flex-col">
                  <span className="truncate">{p.now.title}</span>
                  <span className="truncate text-xs text-muted-foreground">
                    {p.now.artist ?? "unknown artist"}
                    {" · "}
                    <span className="tabular-nums">{since(p.now.since_ms)}</span>
                  </span>
                </div>
              ) : (
                <span className="text-muted-foreground">
                  {p.status === "stopped" ? "not connected" : "nothing to play"}
                </span>
              )}
            </TableCell>
            <TableCell className="text-right tabular-nums">{p.listeners}</TableCell>
            <TableCell>
              <Badge variant={p.status === "playing" ? "default" : "secondary"}>{STATUS_LABEL[p.status]}</Badge>
            </TableCell>
            <TableCell className="w-0">
              {p.status === "playing" && (
                <Button
                  variant="ghost"
                  size="sm"
                  aria-label={`Skip on ${p.name}`}
                  disabled={skipping === p.name}
                  onClick={() => onSkip(p.name)}
                >
                  <SkipForward className="size-4" aria-hidden /> Skip
                </Button>
              )}
            </TableCell>
          </TableRow>
        ))}
      </TableBody>
    </Table>
  )
}
