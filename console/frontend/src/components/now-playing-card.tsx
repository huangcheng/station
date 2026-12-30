import { useState } from "react"
import { Link } from "@tanstack/react-router"
import { Check, Copy, Headphones, SkipForward } from "lucide-react"

import { Button } from "@/components/ui/button"
import { since } from "@/lib/format"
import { StateBadge } from "@/components/state-badge"
import type { Playlist } from "@/lib/types"

/** The stream's address, one click away from a player. */
function StreamUrl({ mount }: { mount: string }) {
  const url = window.location.origin + mount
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
    <div className="flex min-w-0 items-center gap-1 text-muted-foreground">
      <code title={url} className="min-w-0 truncate font-mono text-xs">
        {mount}
      </code>
      <Button
        variant="ghost"
        size="icon-xs"
        title={url}
        aria-label={copied ? "Stream URL copied" : "Copy stream URL for " + mount}
        onClick={copy}
      >
        {copied ? (
          <Check className="size-3.5 text-success" aria-hidden />
        ) : (
          <Copy className="size-3.5" aria-hidden />
        )}
      </Button>
    </div>
  )
}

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
    <article className="channel-strip">
      <div className="min-w-0">
        <div className="flex flex-wrap items-center gap-x-3">
          <h2>
            <Link
              to="/playlists/$name"
              params={{ name: p.name }}
              title="Edit playlist"
              className="wrap-anywhere text-link hover:underline"
            >
              {p.name}
            </Link>
          </h2>
          <StateBadge status={p.status} />
        </div>
        <StreamUrl mount={p.mount} />
      </div>
      <div className="min-w-0">
        <p className="wrap-anywhere text-base font-medium tracking-tight">
          {p.now?.title ?? (p.status === "playing" ? "No track information" : "Nothing is playing")}
        </p>
        {p.now && (
          <p className="wrap-anywhere text-sm text-muted-foreground">{p.now.artist ?? "Unknown artist"}</p>
        )}
        <p className="mt-1 text-xs text-muted-foreground">
          {p.now && <span className="font-mono text-foreground">{since(p.now.since_ms)} · </span>}
          {p.tracks} tracks · {p.order}
        </p>
      </div>
      <div className="flex flex-wrap items-center justify-between gap-3">
        <span className="flex items-center gap-2 font-mono text-sm" title="Listeners">
          <Headphones className="size-4 text-muted-foreground" aria-hidden />
          <span>{p.listeners}</span>
          <span className="sr-only">listeners</span>
        </span>
        {p.status === "playing" && (
          <Button
            variant="outline"
            size="sm"
            aria-label={`Skip on ${p.name} for everyone`}
            disabled={!!skipping}
            onClick={() => onSkip(p.name)}
          >
            <SkipForward aria-hidden /> {skipping === p.name ? "Skipping…" : "Skip for everyone"}
          </Button>
        )}
      </div>
    </article>
  )
}
