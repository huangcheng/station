import type { PlaylistStatus } from "@/lib/types"

const LABEL: Record<PlaylistStatus, string> = {
  playing: "on air",
  stopped: "not connected",
  empty: "nothing to play",
}

export function StateBadge({ status }: { status: PlaylistStatus }) {
  return (
    <span className="console-state" data-tone={status === "playing" ? "ok" : "wait"}>
      {LABEL[status]}
    </span>
  )
}
