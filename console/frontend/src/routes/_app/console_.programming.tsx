import { createFileRoute } from "@tanstack/react-router"
import { useState } from "react"
import { Button } from "@/components/ui/button"
import { Layout, ErrorFlash } from "@/components/shell"
import { useStationQuery } from "@/hooks/use-station-query"
import { useSession } from "@/session"

export const Route = createFileRoute("/_app/console_/programming")({ component: Programming })
type Schedule = {
  playlist: string
  timezone: string
  enabled?: boolean
  public?: boolean
  daily: unknown[]
  weekly?: Record<string, unknown[]>
}
const example = {
  enabled: false,
  public: false,
  playlist: "radio",
  timezone: "UTC",
  daily: [{ start: "06:00", label: "Morning", entries: [{ type: "genre", value: "Ambient" }] }],
}

function Programming() {
  const { put } = useSession()
  const { data, error, refresh } = useStationQuery<{
    available: boolean
    schedule: Schedule | null
    status: string
  }>("/api/schedule", { intervalMs: 30000, pauseWhenHidden: true })
  const changes = useStationQuery<
    { id: number; actor: string; at: number; operation: string; status: number }[]
  >("/api/changes", { intervalMs: 30000, pauseWhenHidden: true })
  const [draft, setDraft] = useState<string | null>(null)
  const [message, update] = useState("")
  const [busy, setBusy] = useState(false)
  const text = draft ?? JSON.stringify(data?.schedule ?? example, null, 2)
  async function save() {
    setBusy(true)
    try {
      const value = JSON.parse(text)
      if (
        value.enabled &&
        !window.confirm(
          "Replace the selectors on /" + value.playlist + " at each scheduled change for everyone?",
        )
      )
        return
      await put("/api/schedule", value)
      await Promise.all([refresh(), changes.refresh()])
      setDraft(null)
      update("Schedule saved")
    } catch (e) {
      update(e instanceof Error ? e.message : "Save failed")
    } finally {
      setBusy(false)
    }
  }
  return (
    <Layout
      group="Configure"
      title="Programming"
      description="Manage one recurring playlist and review recent console actions."
    >
      {error && <ErrorFlash message={error} />}
      {data && (
        <section className="space-y-4 rounded-xl border bg-card p-5">
          <h2 className="text-lg font-semibold">Schedule · {data.status}</h2>
          {!data.available ? (
            <p>Configure persistent console storage to enable programming.</p>
          ) : (
            <>
              <p className="text-sm text-muted-foreground">
                Use an existing playlist and local start times. Set “enabled” to true to run. Add “weekly”
                with day keys such as “sat” to replace that day’s slots. Set “public” to true to share labels
                and recent titles.
              </p>
              <textarea
                aria-label="Schedule JSON"
                spellCheck={false}
                className="min-h-80 w-full rounded-lg border bg-background p-4 font-mono text-sm"
                value={text}
                onChange={(e) => setDraft(e.target.value)}
              />
              <div className="flex items-center gap-3">
                <Button disabled={busy} onClick={save}>
                  Save schedule
                </Button>
                <Button variant="outline" onClick={() => setDraft(null)}>
                  Reset draft
                </Button>
              </div>
              <p role="status">{message}</p>
            </>
          )}
        </section>
      )}
      <section>
        <h2 className="text-lg font-semibold">Recent console actions</h2>
        {changes.error && <ErrorFlash message={changes.error} />}
        {changes.data?.length === 0 && <p>No actions recorded.</p>}
        {changes.data?.map((r) => (
          <div key={r.id} className="flex flex-wrap justify-between gap-3 border-b py-3 text-sm">
            <span>
              {new Date(r.at * 1000).toLocaleString()} · {r.actor}
            </span>
            <code className="break-all">
              {r.operation} · {r.status}
            </code>
          </div>
        ))}
      </section>
    </Layout>
  )
}
