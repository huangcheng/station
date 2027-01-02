import { Clock, ArrowUpRight, ChartNoAxesColumn, Headphones } from "lucide-react"
import { createFileRoute, Link } from "@tanstack/react-router"
import { ErrorFlash, Layout, Loading, Metrics } from "@/components/shell"
import { useStationQuery } from "@/hooks/use-station-query"

export const Route = createFileRoute("/_app/console_/operations")({ component: Operations })
type Data = {
  enabled: boolean
  checks: { subject: string; at: number; issue: string | null }[]
  incidents: {
    id: number
    subject: string
    issue: string
    opened: number
    closed: number | null
    delivery: string
  }[]
  switches: { id: number; name: string; at: number; selected: string | null; reason: string }[]
  audience?: { listener_hours: number | null; seconds: number }
  bytes_sent: number | null
  peak: number | null
  average: number | null
  samples: number
  interval: number
  failures: number
  threshold: number
}
function time(at: number) {
  return new Date(at * 1000).toLocaleString()
}
function Operations() {
  const { data, error } = useStationQuery<Data>("/api/operations", {
    intervalMs: 10000,
    pauseWhenHidden: true,
  })
  return (
    <Layout
      title="Operations"
      actions={
        <Link className="inline-flex items-center gap-1 text-sm text-link" to="/availability">
          Public availability <ArrowUpRight aria-hidden size={16} />
        </Link>
      }
    >
      {error ? (
        <ErrorFlash message={error} />
      ) : !data ? (
        <Loading />
      ) : !data.enabled ? (
        <p>Configure persistent Console storage to start monitoring.</p>
      ) : (
        <>
          <section className="space-y-3" aria-label="Audience over the last 24 hours">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <h2>Audience · last 24 hours</h2>
              <span className="text-xs text-muted-foreground">
                {data.samples} samples · Observed delivery{" "}
                {data.bytes_sent == null
                  ? "—"
                  : (data.bytes_sent / 1048576).toLocaleString(undefined, { maximumFractionDigits: 1 }) +
                    " MiB"}
              </span>
            </div>
            <Metrics
              items={[
                ["Peak listeners", data.peak ?? "—", Headphones],
                ["Mean listeners", data.average?.toFixed(1) ?? "—", ChartNoAxesColumn],
                [
                  "Listener hours",
                  data.audience?.listener_hours == null
                    ? "—"
                    : data.audience.listener_hours > 0 && data.audience.listener_hours < 0.01
                      ? "<0.01"
                      : data.audience.listener_hours.toLocaleString(undefined, { maximumFractionDigits: 2 }),
                  Clock,
                ],
              ]}
            />
            <p className="text-xs text-muted-foreground">
              {data.audience?.seconds
                ? "Estimated from " +
                  (data.audience.seconds / 3600).toFixed(2) +
                  " hours of coverage. Gaps excluded."
                : "Waiting for consecutive listener samples."}
            </p>
          </section>
          <section className="console-panel console-rows">
            <header>
              <h2>Current checks</h2>
              <p className="text-xs text-muted-foreground">
                Every {data.interval} s · Incident after {data.failures} failed checks · Silence below{" "}
                {data.threshold} dBFS
              </p>
            </header>
            {!data.checks.some((c) => c.subject.startsWith("Audio ")) && (
              <p className="text-warning">
                No recent audio checks. Configure audio probes to monitor playback.
              </p>
            )}
            {data.checks.map((c) => (
              <div key={c.subject} className="grid items-center gap-2 sm:grid-cols-[1fr_1fr_auto]">
                <h3 className="font-medium wrap-anywhere">{c.subject}</h3>
                <span className="console-state" data-tone={c.issue ? "wait" : "ok"}>
                  {c.issue ?? "Healthy"}
                </span>
                <time className="font-mono text-xs text-muted-foreground">{time(c.at)}</time>
              </div>
            ))}
          </section>
          <div className="console-split">
            <section className="console-panel console-rows">
              <header>
                <h2>Incidents</h2>
                <span
                  className="console-state"
                  data-tone={data.incidents.some((i) => !i.closed) ? "wait" : "ok"}
                >
                  Open incidents · {data.incidents.filter((i) => !i.closed).length}
                </span>
              </header>
              {!data.incidents.length && (
                <p className="text-sm text-muted-foreground">No incidents recorded.</p>
              )}
              {data.incidents.map((i) => (
                <div className="flex flex-wrap items-center justify-between gap-2 text-sm" key={i.id}>
                  <div>
                    <strong className="break-all">
                      {i.subject} · {i.issue}
                    </strong>
                    <p className="text-muted-foreground">
                      {time(i.opened)} {i.closed ? " – " + time(i.closed) : " · Ongoing"}
                    </p>
                  </div>
                  <div className={i.closed ? "text-success" : "text-warning"}>
                    {i.closed ? "Resolved" : "Open"} · {i.delivery}
                  </div>
                </div>
              ))}
            </section>
            <section className="console-panel console-rows">
              <h2>Channel changes</h2>
              {!data.switches.length && (
                <Link to="/console/routing" className="block text-sm text-link">
                  Configure routing
                </Link>
              )}
              {data.switches.map((s) => (
                <div key={s.id} className="flex flex-wrap justify-between gap-2 text-sm">
                  <strong className="break-all">
                    {s.name} · {s.reason} {s.selected}
                  </strong>
                  <span className="text-muted-foreground">{time(s.at)}</span>
                </div>
              ))}
            </section>
          </div>
        </>
      )}
    </Layout>
  )
}
