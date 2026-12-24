import { useEffect, useState } from "react"
import { createFileRoute } from "@tanstack/react-router"

import { Input } from "@/components/ui/input"
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select"
import { ErrorFlash, EmptyState, Layout, Loading } from "@/components/shell"
import { LogTable } from "@/components/log-table"
import { useSession } from "@/session"
import { ApiError } from "@/api"
import type { LogLine } from "@/lib/types"

export const Route = createFileRoute("/_app/logs")({ component: LogsPage })

const REFRESH_MS = 2000
const LEVELS = ["ALL", "INFO", "WARN", "ERROR", "DEBUG"] as const

/** Observe › Logs: the station's error log, newest first. */
export function LogsPage() {
  const { get } = useSession()
  const [lines, setLines] = useState<LogLine[] | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [q, setQ] = useState("")
  const [level, setLevel] = useState<(typeof LEVELS)[number]>("ALL")

  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | undefined
    const load = async () => {
      if (document.hidden) return schedule()
      const params = new URLSearchParams({ limit: "200" })
      if (q.trim()) params.set("q", q.trim())
      if (level !== "ALL") params.set("level", level)
      try {
        setLines(await get<LogLine[]>(`/api/logs?${params}`))
        setError(null)
      } catch (e) {
        setError(e instanceof ApiError ? e.message : "The station cannot be reached.")
      }
      schedule()
    }
    const schedule = () => { timer = setTimeout(() => void load(), REFRESH_MS) }
    void load()
    return () => { if (timer) clearTimeout(timer) }
  }, [q, level, get])

  return (
    <Layout title="Logs" group="Observe" description="The station's error log, newest first. Refreshed while the page is in view.">
      <div className="flex flex-wrap items-center gap-2">
        <Input className="max-w-sm" aria-label="Search the log" placeholder="Search the log" value={q} onChange={(e) => setQ(e.target.value)} />
        <Select value={level} onValueChange={(v) => setLevel(v as (typeof LEVELS)[number])}>
          <SelectTrigger className="w-36" aria-label="Level">
            <SelectValue />
          </SelectTrigger>
          <SelectContent>
            {LEVELS.map((l) => (
              <SelectItem key={l} value={l}>{l === "ALL" ? "All levels" : l}</SelectItem>
            ))}
          </SelectContent>
        </Select>
      </div>
      {error && <ErrorFlash message={error} />}
      {!error && lines === null && <Loading />}
      {lines && lines.length === 0 && <EmptyState title="Nothing in the log" description="Nothing matches, or the station has been quiet." />}
      {lines && lines.length > 0 && <LogTable lines={lines} />}
    </Layout>
  )
}
