import { Pause, Play } from "lucide-react"
import { useState } from "react"
import { createFileRoute } from "@tanstack/react-router"

import { Button } from "@/components/ui/button"
import { Input } from "@/components/ui/input"
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select"
import { ErrorFlash, EmptyState, Layout, Loading } from "@/components/shell"
import { LogTable } from "@/components/log-table"
import { useStationQuery } from "@/hooks/use-station-query"
import type { LogLine } from "@/lib/types"

export const Route = createFileRoute("/_app/logs")({ component: LogsPage })

const REFRESH_MS = 2000
const LEVELS = ["ALL", "INFO", "WARN", "ERROR", "DEBUG"] as const

/** Operations › Logs. The station's error log is newest first. */
export function LogsPage() {
  const [q, setQ] = useState("")
  const [level, setLevel] = useState<(typeof LEVELS)[number]>("ALL")

  const [expanded, setExpanded] = useState(false)
  const [paused, setPaused] = useState(false)
  const params = new URLSearchParams({ limit: "200" })
  if (q.trim()) params.set("q", q.trim())
  if (level !== "ALL") params.set("level", level)
  const { data: lines, error } = useStationQuery<LogLine[]>(`/api/logs?${params}`, {
    intervalMs: REFRESH_MS,
    pauseWhenHidden: true,
    paused,
  })

  return (
    <Layout
      title="Logs"
      actions={
        <Button variant="outline" disabled={!lines} onClick={() => setPaused(!paused)}>
          {paused ? <Play /> : <Pause />} {paused ? "Resume log" : "Pause log"}
        </Button>
      }
    >
      <div className="console-toolbar">
        <Input
          type="search"
          className="max-w-sm"
          aria-label="Search the log"
          placeholder="Search the log"
          value={q}
          onChange={(e) => {
            setPaused(false)
            setQ(e.target.value)
          }}
        />
        <Select
          value={level}
          onValueChange={(v) => {
            setPaused(false)
            setLevel(v as (typeof LEVELS)[number])
          }}
        >
          <SelectTrigger className="w-36" aria-label="Level">
            <SelectValue />
          </SelectTrigger>
          <SelectContent>
            {LEVELS.map((l) => (
              <SelectItem key={l} value={l}>
                {l === "ALL" ? "All levels" : l}
              </SelectItem>
            ))}
          </SelectContent>
        </Select>
        <span className="text-xs text-muted-foreground">
          {paused ? "Paused" : "Latest 200"} · Newest first
        </span>
      </div>
      <details className="console-panel" onToggle={(event) => setExpanded(event.currentTarget.open)}>
        <summary className="font-medium">Recent console actions</summary>
        {expanded && <ConsoleActions />}
      </details>
      {error && <ErrorFlash message={error} />}
      {!error && lines === null && <Loading />}
      {lines && lines.length === 0 && (
        <EmptyState
          title="Nothing in the log"
          description="Nothing matches, or the station has been quiet."
        />
      )}
      {lines && lines.length > 0 && <LogTable lines={lines} />}
    </Layout>
  )
}

function ConsoleActions() {
  const changes = useStationQuery<
    { id: number; actor: string; at: number; operation: string; status: number }[]
  >("/api/changes", { intervalMs: 30000, pauseWhenHidden: true })
  return (
    <section>
      {changes.error && <ErrorFlash message={changes.error} />}
      {!changes.error && !changes.data && <Loading />}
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
  )
}
