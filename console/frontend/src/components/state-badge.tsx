import { Badge } from "@/components/ui/badge"
import type { PlaylistStatus } from "@/lib/types"

const LABEL: Record<PlaylistStatus, string> = {
  playing: "on air",
  stopped: "not connected",
  empty: "nothing to play",
}

/** A mount's state, as an indicator rather than an action colour: green when it
 *  is streaming, amber when it is not. Lime stays the action accent, so the two
 *  meanings no longer share a colour. */
export function StateBadge({ status }: { status: PlaylistStatus }) {
  const live = status === "playing"
  return (
    <Badge
      variant="secondary"
      className={live ? "gap-1.5 bg-success/15 text-success" : "gap-1.5 bg-warning/15 text-warning"}
    >
      <span aria-hidden className={`size-1.5 rounded-full ${live ? "bg-success" : "bg-warning"}`} />
      {LABEL[status]}
    </Badge>
  )
}
