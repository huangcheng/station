import { useState } from "react"
import { Link } from "@tanstack/react-router"
import { Check, Copy, Headphones, SkipForward } from "lucide-react"

import { Button } from "@/components/ui/button"
import { since } from "@/lib/format"
import { StateBadge } from "@/components/state-badge"
import type { Broadcast, BroadcastChannel } from "@/hooks/use-broadcast"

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
  channel: p,
  onSkip,
  skipping,
}: {
  channel: BroadcastChannel
  onSkip: Broadcast["onSkip"]
  skipping: string | null
}) {
  const { playlist } = p
  return (
    <article className="channel-strip">
      <div className="min-w-0">
        <div className="flex flex-wrap items-center gap-x-3">
          <h2>
            {playlist ? (
              <Link
                to="/playlists/$name"
                params={{ name: p.name }}
                title="Edit playlist"
                className="wrap-anywhere text-link hover:underline"
              >
                {p.name}
              </Link>
            ) : (
              <span className="wrap-anywhere">{p.name}</span>
            )}
          </h2>
          <StateBadge status={p.status} />
        </div>
        <StreamUrl mount={p.mount} />
      </div>
      <div className="min-w-0">
        <p className="wrap-anywhere text-base font-medium tracking-tight">
          {p.now?.title ?? (p.status === "playing" ? "No track information" : "Nothing is playing")}
        </p>
        {playlist?.now && (
          <p className="wrap-anywhere text-sm text-muted-foreground">
            {playlist.now.artist ?? "Unknown artist"}
          </p>
        )}
        <p className="mt-1 text-xs text-muted-foreground">
          {playlist ? (
            <>
              {playlist.now && (
                <span className="font-mono text-foreground">{since(playlist.now.since_ms)} · </span>
              )}
              {playlist.tracks} tracks · {playlist.order}
            </>
          ) : (
            "Listen only"
          )}
        </p>
      </div>
      <div className="flex flex-wrap items-center justify-between gap-3">
        <span className="flex items-center gap-2 font-mono text-sm" title="Listeners">
          <Headphones className="size-4 text-muted-foreground" aria-hidden />
          <span>{p.listeners ?? "—"}</span>
          <span className="sr-only">listeners</span>
        </span>
        {playlist && p.status === "playing" && (
          <Button
            variant="outline"
            size="sm"
            aria-label={`Skip on ${p.name} for everyone`}
            disabled={!!skipping}
            onClick={() => void onSkip(playlist)}
          >
            <SkipForward aria-hidden /> {skipping === p.name ? "Skipping…" : "Skip for everyone"}
          </Button>
        )}
        {!playlist && (
          <Button variant="outline" size="sm" asChild>
            <Link
              to="/listen/$channel"
              params={{ channel: p.mount.slice(1) }}
              aria-label={"Listen to " + p.mount}
            >
              <Headphones aria-hidden /> Listen
            </Link>
          </Button>
        )}
      </div>
    </article>
  )
}
