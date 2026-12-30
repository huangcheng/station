import { createFileRoute } from "@tanstack/react-router"
import { useState } from "react"
import { WeekEditor } from "@/components/week-editor"
import { Button } from "@/components/ui/button"
import { Layout, Loading, ErrorFlash } from "@/components/shell"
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
  function changeSchedule(value: string | null) {
    setDraft(value)
    update("")
  }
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
    <Layout group="Configure" title="Programming">
      {error && <ErrorFlash message={error} />}
      {!error && !data && <Loading />}
      {data && (
        <section className="console-panel space-y-5">
          <header className="flex flex-wrap items-center justify-between gap-2">
            <h2>Weekly schedule</h2>
            <span className="text-sm text-muted-foreground">
              {draft !== null ? "Unsaved changes" : data.status}
            </span>
          </header>
          {!data.available ? (
            <p>Configure persistent console storage to enable programming.</p>
          ) : (
            <>
              <WeekEditor text={text} update={changeSchedule} />
              <details>
                <summary className="mb-2 cursor-pointer text-sm">Advanced schedule JSON</summary>
                <textarea
                  aria-label="Schedule JSON"
                  spellCheck={false}
                  className="min-h-80 w-full rounded-lg border bg-background p-4 font-mono text-sm"
                  value={text}
                  onChange={(e) => changeSchedule(e.target.value)}
                />
              </details>
              <div className="flex flex-wrap items-center gap-3 border-t pt-4">
                <Button disabled={busy} onClick={save}>
                  Save schedule
                </Button>
                <Button
                  variant="outline"
                  disabled={busy || draft === null}
                  onClick={() => changeSchedule(null)}
                >
                  Reset draft
                </Button>
              </div>
              <p role="status" className="text-sm empty:hidden">
                {message}
              </p>
            </>
          )}
        </section>
      )}
      <section>
        <h2 className="text-lg font-semibold">Recent console actions</h2>
        {changes.error && <ErrorFlash message={changes.error} />}
        {changes.data?.length === 0 && (
          <p className="mt-2 text-sm text-muted-foreground">No actions recorded.</p>
        )}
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
