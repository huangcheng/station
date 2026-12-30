import type { PlaylistStatus } from "@/lib/types"

const LABEL: Record<PlaylistStatus, string> = {
  playing: "on air",
  stopped: "not connected",
  empty: "nothing to play",
}

export function StateBadge({ status }: { status: PlaylistStatus }) {
  return (
    <span
      className={
        "inline-flex items-center gap-2 text-xs font-medium " +
        (status === "playing" ? "text-success" : "text-warning")
      }
    >
      <span aria-hidden className="size-1.5 shrink-0 rounded-full bg-current" />
      {LABEL[status]}
    </span>
  )
}
