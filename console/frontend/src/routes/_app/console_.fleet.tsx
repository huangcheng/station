import { createFileRoute, Link } from "@tanstack/react-router"
import { useState } from "react"
import { Server, ArrowUpRight, RadioTower } from "lucide-react"
import { ErrorFlash, Layout, Loading } from "@/components/shell"
import { Button } from "@/components/ui/button"
import { Input } from "@/components/ui/input"
import { useStationQuery } from "@/hooks/use-station-query"
import { useSession } from "@/session"

export const Route = createFileRoute("/_app/console_/fleet")({ component: Fleet })

type Profile = {
  node: string
  label: string
  region: string
  description: string
  capacity: number | null
  maintenance_until: number
}
type Metrics = {
  memory_bytes?: number
  cpu?: number
  uptime?: number
  version?: string
  tx_bps?: number
  rx_bps?: number
  rtt_ms?: number
  mirror?: string
  cert_expires?: number
  peers?: string[]
}
type Snapshot = {
  network:
    | (Omit<Metrics, "peers"> & {
        node: string
        peers: { node: string; connected: boolean }[]
        mounts: { mount: string; owner: string; listeners: number | null }[]
      })
    | null
  members: Record<
    string,
    {
      metrics: Metrics | null
      mode: string | null
      phase: string
      role: string
      seen: number | null
      listeners: number | null
    }
  >
  profiles: Record<string, Profile>
  at: number
}
const fmt = (n: number | undefined | null, d = 1, unit = "") =>
  n == null ? "—" : (n / d).toLocaleString(undefined, { maximumFractionDigits: 1 }) + unit
const time = (s: number) => new Date(s * 1000).toLocaleString()
function Fleet() {
  const { data, error, refresh } = useStationQuery<Snapshot>("/api/fleet", {
    intervalMs: 5000,
    pauseWhenHidden: true,
  })
  const [selected, select] = useState("")
  const net = data?.network
  const names = Array.from(
    new Set([
      ...(net ? [net.node, ...net.peers.map((p) => p.node)] : []),
      ...Object.keys(data?.members ?? {}),
    ]),
  )
  const node = names.includes(selected) ? selected : names[0]
  return (
    <Layout
      group="System"
      title="Fleet"
      description="Explore the gateway’s view and compare it with each agent’s latest report."
      actions={
        <Link to="/console/cluster" className="inline-flex items-center gap-1 text-sm text-link">
          Manage membership <ArrowUpRight size={15} />
        </Link>
      }
    >
      {error ? (
        <ErrorFlash message={error} />
      ) : !data ? (
        <Loading />
      ) : (
        <>
          {!net && <ErrorFlash message="Gateway unavailable. Peer connectivity is unknown." />}
          <div className="grid gap-5 xl:grid-cols-[minmax(0,4fr)_minmax(0,5fr)]">
            <section className="min-w-0">
              <div className="studio-cover rounded-2xl p-5 text-white">
                <h2 className="mb-5 text-lg font-semibold">Topology</h2>
                {names.length === 0 && <p>No node observations.</p>}
                {names.map((name, i) => {
                  const local = net?.node === name
                  const peer = net?.peers.find((p) => p.node === name)
                  const profile = data.profiles[name]
                  const status = local
                    ? "Gateway"
                    : !net
                      ? "Unknown"
                      : peer?.connected
                        ? "Connected"
                        : peer
                          ? "Disconnected"
                          : "No peer link"
                  const Icon = local ? RadioTower : Server
                  const mounts = net?.mounts.filter((m) => m.owner === name)
                  return (
                    <div
                      key={name}
                      className={i && net ? "relative ml-5 border-l border-white/35 pt-3 pl-6" : ""}
                    >
                      {i > 0 && net && (
                        <span
                          className={
                            "absolute top-1/2 left-0 w-6 border-t " +
                            (peer?.connected ? "border-emerald-300" : "border-dashed border-white/40")
                          }
                        />
                      )}
                      <button
                        aria-pressed={node === name}
                        onClick={() => select(name)}
                        className="flex w-full items-start gap-3 rounded-xl border border-white/20 bg-black/25 p-4 text-left hover:bg-black/40 aria-pressed:border-orange-200 aria-pressed:bg-white/15"
                      >
                        <Icon size={19} className="mt-1 shrink-0 text-orange-200" />
                        <span className="grid min-w-0 gap-1 break-all">
                          <strong>{profile?.label || name}</strong>
                          <span className="text-xs text-white/85">
                            {status} {profile?.region && " · " + profile.region}{" "}
                            {profile?.maintenance_until > data.at && " · Maintenance"}
                          </span>
                          {mounts?.length ? (
                            <span className="font-mono text-xs text-orange-100">
                              {mounts.map((m) => m.mount).join(" · ")}
                            </span>
                          ) : null}
                        </span>
                      </button>
                    </div>
                  )
                })}
              </div>
              <p className="my-3 text-xs text-muted-foreground">
                Solid lines show observed gateway links. Dashed lines show nodes without a current link.
              </p>
            </section>
            {node && <Details key={node} data={data} node={node} refresh={refresh} />}
          </div>
        </>
      )}
    </Layout>
  )
}

function Details({ data, node, refresh }: { data: Snapshot; node: string; refresh: () => Promise<void> }) {
  const { put } = useSession()
  const net = data.network,
    member = data.members[node],
    local = net?.node === node
  const metrics: Metrics | undefined = local
    ? { ...net, peers: net.peers.filter((p) => p.connected).map((p) => p.node) }
    : (member?.metrics ?? undefined)
  const history = useStationQuery<{ at: number; rtt_ms: number | null }[]>(
    "/api/fleet/history?node=" + encodeURIComponent(node),
    { intervalMs: 10000, pauseWhenHidden: true },
  )
  const series = [...(history.data ?? [])].reverse()
  const max = Math.max(1, ...series.map((p) => p.rtt_ms ?? 0))
  const [draft, setDraft] = useState<Profile | null>(null)
  const profile = draft ??
    data.profiles[node] ?? {
      node,
      label: "",
      region: "",
      description: "",
      capacity: null,
      maintenance_until: 0,
    }
  const [message, setMessage] = useState("")
  const [busy, setBusy] = useState(false)
  async function save() {
    setBusy(true)
    try {
      await put("/api/fleet/profile", profile)
      await refresh()
      setDraft(null)
      setMessage("Profile saved")
    } catch (e) {
      setMessage(e instanceof Error ? e.message : "Save failed")
    } finally {
      setBusy(false)
    }
  }
  const hosted = net?.mounts.filter((m) => m.owner === node)
  return (
    <section className="min-w-0 space-y-5 rounded-2xl border bg-card p-5">
      <div>
        <h2 className="font-mono text-lg break-all">{node}</h2>
        <p className="text-sm text-muted-foreground">
          {local
            ? "Local gateway"
            : member
              ? [
                  member.role,
                  "Membership " + member.phase,
                  member.mode ? "Agent " + member.mode : "No fresh report",
                ].join(" · ")
              : "Unmanaged peer"}
        </p>
      </div>
      <dl className="grid grid-cols-2 gap-4 text-sm sm:grid-cols-3">
        {[
          ["Release", metrics?.version ?? "—"],
          ["Uptime", fmt(metrics?.uptime, 3600, " h")],
          ["VM memory", fmt(metrics?.memory_bytes, 1048576, " MiB")],
          ["Host CPU", fmt(metrics?.cpu, 1, "%")],
          ["Host input", fmt(metrics?.rx_bps, 1000, " kb/s")],
          ["Host output", fmt(metrics?.tx_bps, 1000, " kb/s")],
          ["Agent round trip", fmt(metrics?.rtt_ms, 1, " ms")],
          ["Local listeners", fmt(member?.listeners)],
          [
            "Certificate expiry",
            metrics?.cert_expires ? new Date(metrics.cert_expires * 1000).toLocaleDateString() : "—",
          ],
        ].map(([key, value]) => (
          <div key={key}>
            <dt className="text-xs text-muted-foreground">{key}</dt>
            <dd className="mt-1 font-medium break-all tabular-nums">{value}</dd>
          </div>
        ))}
      </dl>
      <div className="space-y-1 text-sm break-all">
        {metrics?.mirror && <p>Standby playlist · {metrics.mirror}</p>}
        <p>Reported links · {metrics?.peers?.join(", ") || (metrics?.peers ? "None" : "Unknown")}</p>
        <p>
          Sources ·{" "}
          {hosted?.map((m) => m.mount + " (" + fmt(m.listeners) + ")").join(", ") ||
            (hosted ? "None" : "Unknown")}
        </p>
        {member?.seen && <p className="text-muted-foreground">Last heartbeat · {time(member.seen)}</p>}
      </div>
      {history.error && <ErrorFlash message={history.error} />}
      {!!series.length && (
        <figure>
          <figcaption className="text-xs text-muted-foreground">
            Agent round trips · Last {series.length} reports
          </figcaption>
          <div className="mt-2 flex h-14 items-end gap-px rounded bg-muted px-2">
            {series.map((p) => (
              <span
                key={p.at}
                title={time(p.at) + " · " + fmt(p.rtt_ms, 1, " ms")}
                className="max-w-4 flex-1 bg-primary"
                style={{ height: p.rtt_ms == null ? 0 : Math.max(4, (100 * p.rtt_ms) / max) + "%" }}
              />
            ))}
          </div>
        </figure>
      )}
      <form
        className="grid gap-3 border-t pt-4 text-sm sm:grid-cols-2"
        onSubmit={(e) => {
          e.preventDefault()
          void save()
        }}
      >
        {(["label", "region", "description"] as const).map((k) => (
          <label key={k} className={"grid min-w-0 gap-1 " + (k === "description" ? "sm:col-span-2" : "")}>
            {k === "label" ? "Display name" : k === "region" ? "Region" : "Description"}
            <Input
              value={profile[k]}
              maxLength={k === "description" ? 500 : k === "label" ? 64 : 40}
              onChange={(e) => setDraft({ ...profile, [k]: e.target.value })}
            />
          </label>
        ))}
        <label className="grid gap-1">
          Edge capacity
          <Input
            type="number"
            min={1}
            max={10000000}
            placeholder="Listener limit"
            value={profile.capacity ?? ""}
            onChange={(e) => setDraft({ ...profile, capacity: Number(e.target.value) || null })}
          />
        </label>
        <label className="grid gap-1">
          Maintenance
          <select
            className="rounded-lg border bg-background px-2 py-2"
            value={profile.maintenance_until > data.at ? "current" : "0"}
            onChange={(e) =>
              setDraft({
                ...profile,
                maintenance_until: +e.target.value ? data.at + Number(e.target.value) : 0,
              })
            }
          >
            <option value="0">Off</option>
            {profile.maintenance_until > data.at && (
              <option value="current">Until {time(profile.maintenance_until)}</option>
            )}
            <option value="1800">30 minutes</option>
            <option value="3600">1 hour</option>
            <option value="14400">4 hours</option>
          </select>
        </label>
        <p className="text-xs text-muted-foreground sm:col-span-2">
          Maintenance mutes node alerts and excludes a managed edge from new routed connections. Use Cluster
          to drain traffic.
        </p>
        <div className="flex flex-wrap items-center gap-3 sm:col-span-2">
          <Button disabled={busy || !draft}>Save profile</Button>
          <span role="status">{message}</span>
        </div>
      </form>
    </section>
  )
}
