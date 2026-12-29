import { createFileRoute, Link } from "@tanstack/react-router"
import { ErrorFlash, Layout, Loading } from "@/components/shell"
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
      group="Observe"
      description="Audio checks, listener demand and incident history."
      actions={
        <Link className="text-sm text-link" to="/availability">
          Public availability ↗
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
          <dl className="studio-cover grid grid-cols-2 gap-6 rounded-2xl p-6 text-white lg:grid-cols-5">
            {[
              ["Open incidents", data.incidents.filter((i) => !i.closed).length],
              ["Peak listeners", data.peak ?? "—"],
              ["Mean listeners", data.average?.toFixed(1) ?? "—"],
              ["24h samples", data.samples],
              [
                "Observed delivery",
                data.bytes_sent == null
                  ? "—"
                  : (data.bytes_sent / 1048576).toLocaleString(undefined, { maximumFractionDigits: 1 }) +
                    " MiB",
              ],
            ].map(([label, value]) => (
              <div key={label}>
                <dt className="text-xs text-white/80">{label}</dt>
                <dd className="mt-1 font-serif text-3xl">{value}</dd>
              </div>
            ))}
          </dl>
          <section>
            <h2 className="text-lg font-semibold">Current checks</h2>
            <p className="mb-4 text-sm text-muted-foreground">
              Every {data.interval} s · Incident after {data.failures} failed checks · Silence below{" "}
              {data.threshold} dBFS
            </p>
            {!data.checks.some((c) => c.subject.startsWith("Audio ")) && (
              <p className="mb-3 text-sm text-warning">
                No recent audio checks. Configure audio probes to monitor playback.
              </p>
            )}
            <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-3">
              {data.checks.map((c) => (
                <div key={c.subject} className="rounded-xl border bg-card p-4">
                  <h3 className="font-medium break-all">{c.subject}</h3>
                  <div className={c.issue ? "text-warning" : "text-success"}>{c.issue ?? "Healthy"}</div>
                  <small className="text-muted-foreground">{time(c.at)}</small>
                </div>
              ))}
            </div>
          </section>
          <section>
            <h2 className="text-lg font-semibold">Incidents</h2>
            {!data.incidents.length && (
              <p className="mt-2 text-sm text-muted-foreground">No incidents recorded.</p>
            )}
            {data.incidents.map((i) => (
              <div
                className="flex flex-wrap items-center justify-between gap-2 border-b py-3 text-sm"
                key={i.id}
              >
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
          <section>
            <h2 className="text-lg font-semibold">Channel changes</h2>
            {!data.switches.length && (
              <Link to="/console/routing" className="text-sm text-link">
                Configure routing
              </Link>
            )}
            {data.switches.map((s) => (
              <div key={s.id} className="flex flex-wrap justify-between gap-2 border-b py-3 text-sm">
                <strong className="break-all">
                  {s.name} · {s.reason} {s.selected}
                </strong>
                <span className="text-muted-foreground">{time(s.at)}</span>
              </div>
            ))}
          </section>
        </>
      )}
    </Layout>
  )
}
