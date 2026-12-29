import { createFileRoute, Link } from "@tanstack/react-router"
import { useEffect, useState } from "react"
import { Layout, Loading, ErrorFlash } from "@/components/shell"
import { useSession } from "@/session"
import { useStationQuery } from "@/hooks/use-station-query"

interface Snapshot {
  node: string
  memory_bytes: number
  peers: { node: string; configured: boolean; connected: boolean }[]
  mounts: { mount: string; owner: string; listeners: number | null; peak: number | null }[]
}

export const Route = createFileRoute("/_app/console_/network")({ component: NetworkPage })

function NetworkPage() {
  const { observer, dj } = useSession()
  const { data, error } = useStationQuery<Snapshot>("/api/network", {
    intervalMs: 5000,
    pauseWhenHidden: true,
  })
  const history = useStationQuery<{ at: number; node: string | null; listeners: number | null }[]>(
    "/api/network/history",
    { intervalMs: 30000, pauseWhenHidden: true },
  )
  const counts = Array.isArray(history.data)
    ? history.data.flatMap((row) => (row.listeners === null ? [] : [row.listeners]))
    : []
  const [samples, setSamples] = useState<{ time: string; count: number | null }[]>([])
  const total =
    data?.mounts.reduce<number | null>(
      (sum, m) => (sum === null || m.listeners === null ? null : sum + m.listeners),
      0,
    ) ?? null
  useEffect(() => {
    if (!data && !error) return
    const count = error || !data ? null : total
    setSamples((old) => [...old.slice(-59), { time: new Date().toLocaleTimeString(), count }])
  }, [data, error, total])
  const peak = Math.max(1, ...samples.map((s) => s.count ?? 0))
  return (
    <Layout
      title="Network"
      group="Observe"
      description="Cluster membership and mount ownership as seen by the connected node. Updated every five seconds."
    >
      {error ? (
        <ErrorFlash message={error} />
      ) : !data ? (
        <Loading />
      ) : (
        <>
          <section className="studio-cover rounded-xl p-6 text-white">
            <h2 className="break-all text-xl">{data.node}</h2>
            <p className="text-sm">
              {(data.memory_bytes / 1048576).toFixed(1)} MiB Erlang memory · {data.mounts.length} mounts
            </p>
            <h3 className="mt-6">Listening across mounts · {total ?? "Unavailable"}</h3>
            <div className="mt-2 flex h-16 items-end gap-1" aria-label="Recent listener counts">
              {samples.map((s, i) => (
                <div
                  key={i}
                  title={s.time + " · " + (s.count ?? "Unavailable")}
                  className="max-w-3 flex-1 rounded-t bg-orange-300"
                  style={{ height: s.count === null ? 0 : Math.max(3, (s.count / peak) * 100) + "%" }}
                />
              ))}
            </div>
            <small>Last {samples.length} observations in this tab</small>
          </section>
          <section>
            <h2 className="text-lg font-semibold">Last 24 hours</h2>
            {history.error ? (
              <ErrorFlash message={history.error} />
            ) : !counts.length ? (
              <p>No recorded counts yet.</p>
            ) : (
              <p>
                Peak {Math.max(...counts)} · Average{" "}
                {(counts.reduce((sum, n) => sum + n, 0) / counts.length).toFixed(1)} · {counts.length} valid
                samples · {(history.data?.length ?? 0) - counts.length} unavailable
              </p>
            )}
          </section>
          <section>
            <div className="mb-3 flex flex-wrap items-center justify-between gap-2">
              <h2 className="text-lg font-semibold">Peers</h2>
              {!observer && !dj && (
                <Link to="/console/cluster" className="text-sm font-medium text-link hover:underline">
                  Manage cluster
                </Link>
              )}
            </div>
            {!data.peers.length && <p>No peers configured or connected.</p>}
            {data.peers.map((p) => (
              <p className="flex flex-wrap justify-between gap-3 border-b py-3" key={p.node}>
                <span className="break-all">{p.node}</span>
                <strong className={p.connected ? "text-success" : "text-warning"}>
                  {p.connected ? "Connected" : "Disconnected"}
                </strong>
              </p>
            ))}
          </section>
          <section>
            <h2 className="mb-3 text-lg font-semibold">Mount ownership</h2>
            {!data.mounts.length && <p>No mounts registered.</p>}
            {data.mounts.map((m) => (
              <div
                key={m.mount + m.owner}
                className="flex flex-wrap items-center justify-between gap-3 border-b py-3"
              >
                <div className="break-all">
                  <strong>{m.mount}</strong>
                  <p>{m.owner}</p>
                </div>
                <span className="tabular-nums">
                  {m.listeners ?? "—"} listening · {m.peak ?? "—"} peak
                </span>
              </div>
            ))}
          </section>
        </>
      )}
    </Layout>
  )
}
