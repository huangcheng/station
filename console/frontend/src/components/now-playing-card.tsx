import { useState } from "react"
import { Link } from "@tanstack/react-router"
import { Check, Copy, Headphones, SkipForward } from "lucide-react"

import { Button } from "@/components/ui/button"
import { Card, CardContent } from "@/components/ui/card"
import { since } from "@/lib/format"
import { StateBadge } from "@/components/state-badge"
import type { Playlist } from "@/lib/types"

/** The stream's address, one click away from a player. */
function StreamUrl({ url }: { url: string }) {
  const [copied, setCopied] = useState(false)
  const copy = async () => {
    try {
      await navigator.clipboard.writeText(url)
    } catch {
      const el = document.createElement("textarea")
      el.value = url
      document.body.appendChild(el)
      el.select()
      document.execCommand("copy")
      el.remove()
    }
    setCopied(true)
    setTimeout(() => setCopied(false), 1500)
  }
  return (
    <div className="flex items-center gap-1.5 rounded-md border border-border bg-muted/50 px-2.5 py-1.5">
      <code className="min-w-0 flex-1 truncate font-mono text-xs">{url}</code>
      <Button
        variant="ghost"
        size="icon-xs"
        aria-label={copied ? "Stream URL copied" : "Copy stream URL"}
        onClick={copy}
      >
        {copied ? <Check className="size-3.5 text-success" aria-hidden /> : <Copy className="size-3.5" aria-hidden />}
      </Button>
    </div>
  )
}

/** One mount, as a card: what is playing is the subject, not the mount's name. */
export function NowPlayingCard({
  playlist,
  onSkip,
  skipping,
}: {
  playlist: Playlist
  onSkip: (name: string) => void
  skipping: string | null
}) {
  const p = playlist
  return (
    <Card className="min-w-0 py-0">
      <CardContent className="flex flex-col gap-4 p-5">
        <div className="flex items-center justify-between gap-3">
          <div className="flex min-w-0 items-center gap-2">
            <StateBadge status={p.status} />
            <Link to="/playlists/$name" params={{ name: p.name }} title="Edit playlist"
              className="truncate text-sm font-medium text-link underline-offset-4 hover:underline">{p.name}</Link>
            <span className="truncate font-mono text-xs text-muted-foreground">{p.mount}</span>
          </div>
          <span className="flex shrink-0 items-center gap-1.5 text-xs text-muted-foreground">
            <Headphones className="size-3.5" aria-hidden />
            <span className="tabular-nums">{p.listeners}</span>
          </span>
        </div>

        <div className="min-w-0">
          <p className="text-xl leading-snug font-semibold tracking-tight break-words [display:-webkit-box] [-webkit-line-clamp:2] [-webkit-box-orient:vertical] overflow-hidden">
            {p.now?.title ?? "Nothing is playing"}
          </p>
          <p className="mt-0.5 truncate text-[13px] text-muted-foreground">
            {p.now ? (p.now.artist ?? "unknown artist") : p.name}
          </p>
        </div>

        <StreamUrl url={`${window.location.origin}${p.mount}`} />

        <div className="flex items-center justify-between gap-3 border-t border-border pt-3">
          <span className="flex flex-wrap items-center gap-x-2 gap-y-1 text-xs text-muted-foreground">
            {p.now && (
              <span>
                <span className="font-medium text-foreground tabular-nums">{since(p.now.since_ms)}</span> playing
              </span>
            )}
            {p.now && <span aria-hidden>·</span>}
            <span className="tabular-nums">{p.tracks} tracks</span>
            <span aria-hidden>·</span>
            <span>{p.order}</span>
          </span>
          {p.status === "playing" && (
            <Button
              variant="outline"
              size="sm"
              aria-label={`Skip on ${p.name}`}
              disabled={!!skipping}
              onClick={() => onSkip(p.name)}
            >
              <SkipForward className="size-3.5" aria-hidden /> {skipping === p.name ? "Skipping…" : "Skip for everyone"}
            </Button>
          )}
        </div>
      </CardContent>
    </Card>
  )
}
