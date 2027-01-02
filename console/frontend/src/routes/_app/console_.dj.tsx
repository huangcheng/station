import { BrandMark } from "@/components/navigation"
import { LocalClock, ThemeToggle, Loading } from "@/components/shell"
import { SkipForward } from "lucide-react"
import { createFileRoute } from "@tanstack/react-router"
import { useState } from "react"
import { Button } from "@/components/ui/button"
import { useStationQuery } from "@/hooks/use-station-query"
import { useSession } from "@/session"

export const Route = createFileRoute("/_app/console_/dj")({ component: DJ })

function DJ() {
  const { logout, post } = useSession()
  const [message, update] = useState("")
  const [busy, setBusy] = useState(false)
  const { data, error, refresh } = useStationQuery<{ mount: string; title: string | null; status: string }[]>(
    "/api/dj",
    { intervalMs: 5000, pauseWhenHidden: true },
  )
  async function skip(mount: string) {
    if (!window.confirm("Skip the current track for everyone on " + mount + "?")) return
    setBusy(true)
    try {
      await post("/api/playlists" + mount + "/skip")
      update("Skip requested on " + mount)
      await refresh()
    } catch {
      update("Could not skip on " + mount)
    } finally {
      setBusy(false)
    }
  }
  return (
    <main className="station-console mx-auto max-w-3xl space-y-5 p-4 sm:p-8">
      <title>DJ desk · Station Console</title>
      <header className="flex flex-wrap items-center justify-between gap-3 border-b pb-4">
        <BrandMark />
        <div className="flex items-center gap-2">
          <ThemeToggle />
          <Button variant="outline" onClick={logout}>
            Sign out
          </Button>
        </div>
      </header>
      <div className="flex items-center justify-between">
        <h1 className="text-lg font-semibold tracking-tight">DJ desk</h1>
        <LocalClock />
      </div>
      <p role="status" className="text-sm text-muted-foreground empty:hidden">
        {error || message || (data?.length === 0 ? "No assigned playlists are available." : "")}
      </p>
      {!data && !error && <Loading />}
      {data?.map((row) => (
        <section key={row.mount} className="console-panel flex flex-wrap items-center justify-between gap-3">
          <div className="min-w-0">
            <p className="flex flex-wrap items-center gap-2">
              <code className="text-xs wrap-anywhere text-muted-foreground">{row.mount}</code>
              <span
                className="console-state"
                data-tone={error ? "bad" : row.status === "playing" ? "ok" : "wait"}
              >
                {error ? "Unavailable" : row.status}
              </span>
            </p>
            <h2 className="mt-2 text-lg leading-snug font-medium tracking-tight wrap-anywhere">
              {row.title || "No track information"}
            </h2>
          </div>
          <Button
            variant="outline"
            disabled={busy || !!error || row.status !== "playing"}
            onClick={() => skip(row.mount)}
          >
            <SkipForward /> Skip for everyone
          </Button>
        </section>
      ))}
    </main>
  )
}
