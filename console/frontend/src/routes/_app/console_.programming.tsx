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

type Preview = {
  windows: { at: string; label: string; order: string; tracks: number }[]
  remaining: number
}

function Programming() {
  const { put, post } = useSession()
  const { data, error, refresh } = useStationQuery<{
    available: boolean
    schedule: Schedule | null
    status: string
  }>("/api/schedule", { intervalMs: 30000, pauseWhenHidden: true })
  const [preview, setPreview] = useState<{ text: string; data: Preview } | null>(null)
  const [draft, setDraft] = useState<string | null>(null)
  const [message, update] = useState("")
  const [pending, setPending] = useState<"preview" | "save" | null>(null)
  const busy = pending !== null
  const text = draft ?? JSON.stringify(data?.schedule ?? example, null, 2)
  function changeSchedule(value: string | null) {
    setPreview(null)
    setDraft(value)
    update("")
  }
  async function checkSchedule() {
    setPending("preview")
    update("")
    setPreview(null)
    try {
      const data = await post<Preview>("/api/schedule/preview", JSON.parse(text))
      setPreview({ text, data })
    } catch (e) {
      update(e instanceof Error ? e.message : "Preview failed")
    } finally {
      setPending(null)
    }
  }
  async function save() {
    setPending("save")
    try {
      const value = JSON.parse(text)
      if (
        value.enabled &&
        !window.confirm(
          "Update the selection and playback order on /" +
            value.playlist +
            " at each scheduled change for everyone?",
        )
      )
        return
      await put("/api/schedule", value)
      await refresh()
      setPreview(null)
      setDraft(null)
      update("Schedule saved")
    } catch (e) {
      update(e instanceof Error ? e.message : "Save failed")
    } finally {
      setPending(null)
    }
  }
  return (
    <Layout title="Programming">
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
              <fieldset disabled={busy}>
                <WeekEditor text={text} update={changeSchedule} />
              </fieldset>
              <details>
                <summary className="mb-2 cursor-pointer text-sm">Advanced schedule JSON</summary>
                <textarea
                  aria-label="Schedule JSON"
                  disabled={busy}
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
                <Button variant="outline" disabled={busy} onClick={checkSchedule}>
                  {pending === "preview" ? "Checking tracks…" : "Preview 24 hours"}
                </Button>
                <Button
                  variant="ghost"
                  disabled={busy || draft === null}
                  onClick={() => changeSchedule(null)}
                >
                  Reset draft
                </Button>
              </div>
              {preview?.text === text && (
                <section className="console-panel console-rows" aria-label="Schedule preview">
                  <header>
                    <h2>Next 24 hours</h2>
                    <span className="text-xs text-muted-foreground">Preview only · nothing saved</span>
                  </header>
                  {preview.data.windows.map((row, index) => (
                    <div key={row.at} className="flex flex-wrap items-center gap-3">
                      <time className="font-mono text-xs text-muted-foreground" dateTime={row.at}>
                        {index ? row.at.replace("T", " ") : "Now"}
                      </time>
                      <span className="mr-auto font-medium">{row.label}</span>
                      {row.tracks ? (
                        <span>
                          {row.tracks} {row.tracks === 1 ? "track" : "tracks"} · {row.order}
                        </span>
                      ) : (
                        <span className="console-state" data-tone="wait">
                          No matches · keep current playlist
                        </span>
                      )}
                    </div>
                  ))}
                  {!!preview.data.remaining && (
                    <p>Showing the first 12 slots. {preview.data.remaining} more scheduled.</p>
                  )}
                </section>
              )}
              <p role="status" className="text-sm empty:hidden">
                {message}
              </p>
            </>
          )}
        </section>
      )}
    </Layout>
  )
}
