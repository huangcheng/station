import { SampleChart } from "@/components/sample-chart"
import { createFileRoute, Link } from "@tanstack/react-router"
import { useState } from "react"
import { Server, RadioTower } from "lucide-react"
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
type Agent = { current: string; staged?: string | null; previous?: string | null }
type AgentUpdate = {
  member_id: number
  action: "upgrade" | "rollback"
  target: string
  status: "Queued" | "Checking" | "Confirmed" | "Restored" | "Unconfirmed"
  requested: number
}
type Metrics = {
  agent?: Agent | null
  manage?: boolean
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
type FleetTask = { member_id: number; label: string; kind: string; status: string; revision: string }
type Snapshot = {
  agent_updates?: AgentUpdate[]
  tasks?: FleetTask[]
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
      id: number
      revision: number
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
      title="Fleet"
      actions={
        <Button asChild>
          <Link to="/console/cluster" hash="connect">
            Connect device
          </Link>
        </Button>
      }
    >
      {error ? (
        <ErrorFlash message={error} />
      ) : !data ? (
        <Loading />
      ) : (
        <>
          {!net && <ErrorFlash message="Gateway unavailable. Peer connectivity is unknown." />}
          <div className="console-split fleet-view">
            <section className="min-w-0">
              <div className="console-panel">
                <h2 className="mb-4 text-lg font-semibold">Topology</h2>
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
                      className={i && net ? "relative ml-5 border-l border-border pt-3 pl-6" : ""}
                    >
                      {i > 0 && net && (
                        <span
                          className={
                            "absolute top-1/2 left-0 w-6 border-t " +
                            (peer?.connected ? "border-success" : "border-dashed border-muted-foreground")
                          }
                        />
                      )}
                      <button
                        aria-pressed={node === name}
                        onClick={() => select(name)}
                        className="flex w-full items-start gap-3 rounded-md border px-3 py-3 text-left text-sm hover:bg-muted aria-pressed:border-link aria-pressed:bg-accent"
                      >
                        <Icon size={19} className="mt-1 shrink-0 text-link" />
                        <span className="grid min-w-0 gap-1 break-all">
                          <strong>{profile?.label || name}</strong>
                          <span className="text-xs text-muted-foreground">
                            {status} {profile?.region && " · " + profile.region}{" "}
                            {profile?.maintenance_until > data.at && " · Maintenance"}
                          </span>
                          {mounts?.length ? (
                            <span className="font-mono text-xs text-link">
                              {mounts.map((m) => m.mount).join(" · ")}
                            </span>
                          ) : null}
                        </span>
                      </button>
                    </div>
                  )
                })}
              </div>
              <p className="my-3 text-xs leading-relaxed text-muted-foreground">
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
  const { put, post } = useSession()
  const [taskMessage, setTaskMessage] = useState("")
  async function requestTask(task: FleetTask) {
    if (
      !window.confirm(
        "Request " + task.kind + " · " + task.label + " on " + node + "? A host administrator must approve.",
      )
    )
      return
    try {
      await post("/api/fleet/" + task.member_id + "/task", { label: task.label, revision: task.revision })
      await refresh()
      setTaskMessage("Requested. Host approval expires in five minutes.")
    } catch (error) {
      setTaskMessage(error instanceof Error ? error.message : "Task unavailable")
    }
  }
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
    <section className="console-panel space-y-5">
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
      <dl className="grid grid-cols-2 gap-x-3 gap-y-4 border-y py-4 text-sm sm:grid-cols-3">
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
            <dd className="mt-1 text-base font-medium wrap-anywhere">{value}</dd>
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
        {member?.metrics?.manage && member.phase === "active" && member.mode === "active" && (
          <nav className="flex flex-wrap gap-2" aria-label="Manage broadcasts">
            <Button variant="outline" asChild>
              <Link to="/library" hash={"device-" + member.id}>
                Library
              </Link>
            </Button>
            <Button variant="outline" asChild>
              <Link to="/playlists" hash={"device-" + member.id}>
                Playlists
              </Link>
            </Button>
            <Button variant="outline" asChild>
              <Link to="/console/programming" hash={"device-" + member.id}>
                Schedule
              </Link>
            </Button>
          </nav>
        )}
        {member && !local && (
          <AgentBuilds key={member.id} member={member} node={node} data={data} refresh={refresh} />
        )}
        {data.tasks
          ?.filter((task) => task.member_id === member?.id)
          .map((task) => (
            <div key={task.label} className="flex flex-wrap items-center justify-between gap-2">
              <span>
                {task.kind} · {task.label}
              </span>
              {task.status === "Ready" ? (
                <Button variant="outline" onClick={() => requestTask(task)}>
                  Request
                </Button>
              ) : (
                <span className="text-muted-foreground">{task.status}</span>
              )}
            </div>
          ))}
        {taskMessage && <p role="status">{taskMessage}</p>}
        {member?.seen && <p className="text-muted-foreground">Last heartbeat · {time(member.seen)}</p>}
      </div>
      {history.error && <ErrorFlash message={history.error} />}
      {!!series.length && (
        <SampleChart
          compact
          samples={series.map((s) => ({ at: s.at, value: s.rtt_ms }))}
          label="Agent round trips"
          unit="ms"
        />
      )}
      <form
        className="grid gap-3 border-t pt-4 text-sm sm:grid-cols-2"
        onSubmit={(e) => {
          e.preventDefault()
          void save()
        }}
      >
        <h3 className="font-semibold sm:col-span-2">Node profile</h3>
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

function AgentBuilds({
  member,
  node,
  data,
  refresh,
}: {
  member: Snapshot["members"][string]
  node: string
  data: Snapshot
  refresh: () => Promise<void>
}) {
  const { post } = useSession()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState("")
  const agent = member.metrics?.agent
  const updates = data.agent_updates ?? []
  const latest = updates.find((item) => item.member_id === member.id)
  const pending = updates.find((item) => item.status === "Queued" || item.status === "Checking")
  const connected = data.network?.peers.some((p) => p.node === node && p.connected)
  const ready = connected && member.phase === "active" && member.mode === "active"
  if (!agent && !latest) return null

  async function change(action: AgentUpdate["action"], target: string) {
    const verb = action === "upgrade" ? "Upgrade" : "Roll back"
    if (
      !agent ||
      !window.confirm(
        verb +
          " the agent on " +
          node +
          "?\n\nTarget SHA-256\n" +
          target +
          "\n\nOnly the agent restarts. If renewal fails for 20 seconds, the device disconnects.",
      )
    )
      return
    setBusy(true)
    setError("")
    try {
      await post("/api/fleet/" + member.id + "/agent", {
        action,
        revision: member.revision,
        current: agent.current,
        target,
      })
      await refresh()
    } catch (e) {
      setError(e instanceof Error ? e.message : "Refresh to check the agent before retrying.")
    } finally {
      setBusy(false)
    }
  }

  return (
    <section aria-label="Agent builds" className="my-4 space-y-2 border-t pt-4">
      <div className="flex flex-wrap items-baseline justify-between gap-2">
        <h3 className="font-medium">Agent build</h3>
        <code title={agent?.current} className="text-sm">
          {agent?.current.slice(0, 12) ?? "No fresh report"}
        </code>
      </div>
      {(["upgrade", "rollback"] as const).map((action) => {
        const upgrade = action === "upgrade"
        const target = upgrade ? agent?.staged : agent?.previous
        if (!target || (!upgrade && target === agent?.staged)) return null
        return (
          <div key={action} className="flex items-center justify-between gap-2">
            <span className="flex flex-wrap gap-x-2 text-sm text-muted-foreground">
              {upgrade ? "Staged" : "Previous"} <code title={target}>{target.slice(0, 12)}</code>
            </span>
            <Button
              size="sm"
              variant="outline"
              disabled={busy || !!pending || !ready}
              onClick={() => change(action, target)}
            >
              {upgrade ? "Upgrade agent" : "Roll back agent"}
            </Button>
          </div>
        )
      })}
      {latest && (
        <p role="status" className="text-sm">
          {latest.status === "Restored" ? (
            <>
              Restored the previous agent after <code>{latest.target.slice(0, 12)}</code> failed its checks.
            </>
          ) : (
            <>
              {latest.status} · {latest.action} to <code>{latest.target.slice(0, 12)}</code>
              {latest.status === "Confirmed" && " · Check playback"}
              {latest.status === "Unconfirmed" && " · Check the service and current build before retrying"}
            </>
          )}
        </p>
      )}
      {pending && pending.member_id !== member.id && <p>Another agent switch is in progress.</p>}
      {!ready && (agent?.staged || agent?.previous) && (
        <p>Reconnect and resume the device to switch builds.</p>
      )}
      {error && <ErrorFlash message={error} />}
    </section>
  )
}
