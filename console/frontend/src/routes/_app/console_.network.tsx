import { Headphones, MemoryStick, RadioTower, Settings2 } from "lucide-react"
import { SampleChart } from "@/components/sample-chart"
import { Button } from "@/components/ui/button"
import { createFileRoute, Link } from "@tanstack/react-router"
import { useEffect, useState } from "react"
import { Layout, Loading, ErrorFlash, Metrics } from "@/components/shell"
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
  const [period, setPeriod] = useState("Last 24 hours")
  const live = period === "This tab"
  const [samples, setSamples] = useState<{ at: number; value: number | null }[]>([])
  const total =
    data?.mounts.reduce<number | null>(
      (sum, m) => (sum === null || m.listeners === null ? null : sum + m.listeners),
      0,
    ) ?? null
  useEffect(() => {
    if (!data && !error) return
    const count = error || !data ? null : total
    setSamples((old) => [...old.slice(-59), { at: Date.now() / 1000, value: count }])
  }, [data, error, total])
  const recorded = Array.isArray(history.data)
    ? history.data.map((r) => ({ at: r.at, value: r.listeners })).reverse()
    : []
  return (
    <Layout
      title="Network"
      group="Observe"
      actions={
        !observer &&
        !dj && (
          <Button asChild>
            <Link to="/console/cluster">
              <Settings2 aria-hidden />
              Manage cluster
            </Link>
          </Button>
        )
      }
    >
      {error ? (
        <ErrorFlash message={error} />
      ) : !data ? (
        <Loading />
      ) : (
        <>
          <Metrics
            items={[
              ["Listeners", total ?? "—", Headphones],
              ["Mounts", data.mounts.length, RadioTower],
              [
                "VM memory",
                <>
                  {(data.memory_bytes / 1048576).toFixed(1)} <small>MiB</small>
                </>,
                MemoryStick,
              ],
            ]}
          />
          <section className="console-panel space-y-4">
            <div className="flex flex-wrap items-center justify-between gap-3">
              <h2 className="wrap-anywhere">{data.node}</h2>
              <div className="console-segments" role="group" aria-label="Listener history">
                {["Last 24 hours", "This tab"].map((text) => (
                  <Button
                    key={text}
                    size="sm"
                    aria-pressed={period === text}
                    variant="ghost"
                    onClick={() => setPeriod(text)}
                  >
                    {text}
                  </Button>
                ))}
              </div>
            </div>
            {!live && history.error ? (
              <ErrorFlash message={history.error} />
            ) : !live && !history.data ? (
              <Loading />
            ) : (
              <SampleChart
                key={period}
                samples={live ? samples : recorded}
                label="Recent listener counts"
                unit="listening"
              />
            )}
            {live ? (
              <p className="text-xs text-muted-foreground">
                Up to 60 observations, sampled every five seconds while this tab is visible.
              </p>
            ) : (
              !history.error &&
              recorded.length > 0 && (
                <p className="text-xs text-muted-foreground">
                  {counts.length > 0 && (
                    <>
                      Peak {Math.max(...counts)} · Average{" "}
                      {(counts.reduce((sum, n) => sum + n, 0) / counts.length).toFixed(1)} ·{" "}
                    </>
                  )}
                  {counts.length} valid samples · {recorded.length - counts.length} unavailable
                </p>
              )
            )}
          </section>
          <div className="console-split">
            <section className="console-panel console-rows">
              <h2>Peers</h2>
              {!data.peers.length && (
                <p className="text-muted-foreground">No peers configured or connected.</p>
              )}
              {data.peers.map((p) => (
                <div className="flex flex-wrap items-center justify-between gap-2" key={p.node}>
                  <span className="font-mono text-[13px] wrap-anywhere">{p.node}</span>
                  <span className="console-state" data-tone={p.connected ? "ok" : "wait"}>
                    {p.connected ? "Connected" : "Disconnected"}
                  </span>
                </div>
              ))}
            </section>
            <section className="console-panel console-rows">
              <h2>Mount ownership</h2>
              {!data.mounts.length && <p className="text-muted-foreground">No mounts registered.</p>}
              {data.mounts.map((m) => (
                <div key={m.mount + m.owner} className="flex flex-wrap items-center justify-between gap-2">
                  <div className="font-mono text-[13px] wrap-anywhere">
                    <strong>{m.mount}</strong>
                    <p className="text-xs text-muted-foreground">{m.owner}</p>
                  </div>
                  <span className="tabular-nums">
                    {m.listeners ?? "—"} listening · {m.peak ?? "—"} peak
                  </span>
                </div>
              ))}
            </section>
          </div>
        </>
      )}
    </Layout>
  )
}
