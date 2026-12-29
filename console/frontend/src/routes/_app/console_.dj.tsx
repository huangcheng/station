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
    <main className="max-w-3xl mx-auto p-6 space-y-6">
      <header className="flex items-center justify-between">
        <h1 className="font-serif text-3xl">DJ desk</h1>
        <Button variant="outline" onClick={logout}>
          Sign out
        </Button>
      </header>
      <p role="status">
        {error ||
          message ||
          (data?.length === 0 ? "No assigned playlists are available." : "Your broadcasts")}
      </p>
      {data?.map((row) => (
        <section key={row.mount} className="studio-cover text-white rounded-xl p-6 space-y-3">
          <p>
            {row.mount} · {row.status}
          </p>
          <h2 className="text-2xl">{row.title || "No track information"}</h2>
          <Button
            variant="secondary"
            disabled={busy || !!error || row.status !== "playing"}
            onClick={() => skip(row.mount)}
          >
            Skip for everyone
          </Button>
        </section>
      ))}
    </main>
  )
}
