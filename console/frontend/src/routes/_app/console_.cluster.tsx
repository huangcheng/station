import { createFileRoute, useLocation } from "@tanstack/react-router"
import { useState } from "react"
import { Copy, Plus, RefreshCw, Server, Waypoints, RadioTower, UserRoundCheck } from "lucide-react"
import { ErrorFlash, Layout, Loading, Metrics } from "@/components/shell"
import { Button } from "@/components/ui/button"
import { Dialog, DialogContent, DialogFooter } from "@/components/ui/dialog"
import { Input } from "@/components/ui/input"
import { useStationQuery } from "@/hooks/use-station-query"
import { useSession } from "@/session"

export const Route = createFileRoute("/_app/console_/cluster")({ component: ClusterPage })

type Peer = { node: string; configured: boolean; connected: boolean }
const roles = {
  edge: "Serves listeners using sources on other nodes.",
  origin: "Hosts sources for the cluster. Accepts no local listeners.",
  hybrid: "Hosts sources and serves local listeners.",
}
type Role = keyof typeof roles
type Member = {
  paired?: boolean
  role: Role
  id: number
  node: string
  phase: "invited" | "pending" | "active" | "draining" | "revoked" | "expired"
  expires: number
  revision: number
  seen: number | null
  mode: "active" | "draining" | "isolated" | null
  listeners: number | null
  fresh: boolean
}
type Overview = {
  network: { node: string; peers: Peer[]; mounts: { mount: string; owner: string }[] } | null
  members: Member[]
  events: { id: number; node: string; action: string; actor: string; at: number }[]
  persistent: boolean
}
type Ticket = { sha256?: string; node: string; expires: number; token: string }

const actions = {
  approve: [
    "Approve",
    "Allow this node to join in the selected role. Confirm its identity with the node operator first.",
  ],
  drain: [
    "Drain",
    "Stop accepting new listeners on this node. Existing streams continue until listeners leave. Route new traffic elsewhere first.",
  ],
  resume: ["Resume", "Allow this node to accept new listeners again."],
  revoke: [
    "Revoke",
    "Invalidate this invitation or credential immediately. The node disconnects from peers and closes local listener streams on its next check or when its 20-second lease expires. Remove network access separately.",
  ],
}
type Action = keyof typeof actions
type Prompt = { invite: string; role?: Role; paired?: boolean } | { action: Action; member: Member }
const choices: Record<Member["phase"], Action[]> = {
  invited: ["revoke"],
  pending: ["approve", "revoke"],
  active: ["drain", "revoke"],
  draining: ["resume", "revoke"],
  expired: [],
  revoked: [],
}
const eventLabels: Record<string, string> = {
  invited: "Invitation issued",
  claimed: "Approval requested",
  expired: "Invitation expired",
  approve: "Membership approved",
  revoke: "Access revoked",
  cancel: "Invitation canceled",
  remove: "Node removed",
  forget: "Invitation record removed",
  drain: "Drain requested",
  resume: "Resume requested",
}
function time(seconds: number) {
  return new Date(seconds * 1000).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" })
}

function ClusterPage() {
  const { data, error, refresh } = useStationQuery<Overview>("/api/cluster", {
    intervalMs: 5000,
    pauseWhenHidden: true,
  })
  const [removal, setRemoval] = useState<Removal | null>(null)
  const [notice, setNotice] = useState("")
  const connect = useLocation({ select: (s) => s.hash === "connect" })
  const [prompt, setPrompt] = useState<Prompt | null>(
    connect ? { invite: "", role: "hybrid", paired: true } : null,
  )
  const network = data?.network
  const others = network?.peers.filter((p) => !data?.members.some((m) => m.node === p.node)) ?? []
  const invite = (node = "", role: Role = "edge") => {
    setNotice("")
    setPrompt({ invite: node, role })
  }
  return (
    <Layout
      title="Cluster management"
      actions={
        <>
          <Button variant="outline" size="icon" aria-label="Refresh cluster" onClick={refresh}>
            <RefreshCw />
          </Button>
          <Button disabled={!network || !!error} onClick={() => invite()}>
            <Plus />
            Invite node
          </Button>
        </>
      }
    >
      {notice && (
        <p role="status" className="text-sm text-success break-all">
          {notice}
        </p>
      )}
      {error ? (
        <ErrorFlash message={error} />
      ) : !data ? (
        <Loading />
      ) : (
        <>
          {!data.persistent && (
            <p role="alert" className="text-sm text-warning">
              Membership is stored in memory. Restarting Console will disconnect managed edges.
            </p>
          )}
          <section className="flex flex-wrap items-center justify-between gap-4">
            <div className="min-w-0">
              <div className="flex items-center gap-2 text-xs font-medium text-muted-foreground">
                <Waypoints size={16} />
                Local station
              </div>
              <h2 className="my-1 wrap-anywhere font-mono">{network?.node ?? "Network unavailable"}</h2>
            </div>
            <div className="min-w-0 flex-1 basis-[28rem]">
              <Metrics
                items={[
                  [
                    "Connected peers",
                    network ? network.peers.filter((p) => p.connected).length : "—",
                    Waypoints,
                  ],
                  ["Mounts", network?.mounts.length ?? "—", RadioTower],
                  [
                    "Pending approval",
                    data.members.filter((m) => m.phase === "pending").length,
                    UserRoundCheck,
                  ],
                ]}
              />
            </div>
          </section>
          <section>
            <h2 className="mb-3 text-lg font-semibold">Node membership</h2>
            <div className="divide-y rounded-xl border bg-card">
              {!data.members.length && (
                <div className="flex items-start gap-4 p-6">
                  <Server className="shrink-0 text-muted-foreground" />
                  <div>
                    <h3 className="font-medium">No managed nodes yet</h3>
                    <p className="mt-1 text-sm text-muted-foreground">
                      Invite a node, then approve its request when the agent checks in.
                    </p>
                  </div>
                </div>
              )}
              {data.members.map((m) => (
                <MemberRow
                  key={m.id}
                  member={m}
                  network={data.network}
                  open={setPrompt}
                  remove={setRemoval}
                />
              ))}
            </div>
          </section>
          {!!others.length && (
            <section>
              <h2 className="text-lg font-semibold">Unmanaged peers</h2>
              <p className="mt-1 mb-3 text-sm text-muted-foreground">
                These peers use existing distribution settings. Choose a role that matches each node’s
                workload.
              </p>
              <div className="divide-y rounded-xl border bg-card">
                {others.map((p) => {
                  const mounts = network?.mounts.filter((m) => m.owner === p.node) ?? []
                  return (
                    <div key={p.node} className="flex flex-wrap items-center gap-3 p-4">
                      <div className="min-w-0 flex-1 basis-48">
                        <h3 className="font-mono text-sm break-all">{p.node}</h3>
                        <p className="mt-1 text-xs text-muted-foreground break-all">
                          {p.configured ? "Configured" : "Discovered"}{" "}
                          {mounts.length > 0 && "· Hosts " + mounts.map((m) => m.mount).join(", ")}
                        </p>
                      </div>
                      <Connection connected={p.connected} />

                      <Button
                        size="sm"
                        variant="outline"
                        onClick={() => invite(p.node, mounts.length ? "hybrid" : "edge")}
                      >
                        Invite
                      </Button>
                      <RemoveButton node={p.node} network={data.network} open={setRemoval} />
                    </div>
                  )
                })}
              </div>
            </section>
          )}
          <section>
            <h2 className="text-lg font-semibold">Recent activity</h2>
            {!data.events.length && (
              <p className="mt-2 text-sm text-muted-foreground">
                Invitations and membership changes will appear here.
              </p>
            )}
            <ol className="mt-2 divide-y text-sm">
              {data.events.map((e) => (
                <li key={e.id} className="flex flex-wrap items-center justify-between gap-2 py-3">
                  <div className="break-all">
                    <strong className="font-medium">{eventLabels[e.action] ?? e.action}</strong> ·{" "}
                    <span className="font-mono text-xs">{e.node}</span>
                  </div>
                  <span className="font-mono text-xs wrap-anywhere text-muted-foreground">
                    {e.actor} · {time(e.at)}
                  </span>
                </li>
              ))}
            </ol>
          </section>
        </>
      )}
      {removal && (
        <RemovalDialog
          target={removal}
          unavailable={!!error || !network}
          close={() => setRemoval(null)}
          done={() => {
            setNotice(
              removal.node +
                (removal.record_only ? " invitation record removed." : " removed from the fleet."),
            )
            setRemoval(null)
            void refresh()
          }}
        />
      )}
      {prompt && (
        <MembershipDialog
          prompt={prompt}
          close={() => setPrompt(null)}
          refresh={refresh}
          unavailable={!!error}
        />
      )}
    </Layout>
  )
}

function Connection({ connected }: { connected?: boolean }) {
  return (
    <span
      className={
        "flex items-center gap-1.5 text-xs font-medium " +
        (connected ? "text-success" : "text-muted-foreground")
      }
    >
      <span className="size-2 rounded-full bg-current" />
      {connected === undefined ? "Link unknown" : connected ? "Connected" : "Disconnected"}
    </span>
  )
}

function canceled(m: Member) {
  // Revision 1 is the invitation. A direct revocation at revision 2 predates any claim.
  return m.phase === "revoked" && m.revision === 2
}

function membershipLabel(m: Member) {
  if (canceled(m)) return "Invitation canceled"
  if (m.phase === "pending") return "Pending approval"
  if (m.phase === "active" && (!m.fresh || m.mode !== "active")) return "Approved"
  if (m.phase === "draining") {
    if (!m.fresh || m.mode !== "draining") return "Drain requested"
    if (m.listeners === 0) return "Drained"
  }
  return m.phase
}

function MemberRow({
  member: m,
  network,
  open,
  remove,
}: {
  remove: (target: Removal) => void
  member: Member
  network: Overview["network"]
  open: (prompt: Prompt) => void
}) {
  const connected = network ? network.peers.some((p) => p.node === m.node && p.connected) : undefined
  const buttons = choices[m.phase].filter((action) => m.role !== "origin" || action !== "drain")
  const hosted = network?.mounts.filter((mount) => mount.owner === m.node)
  return (
    <article className="p-4 sm:p-5">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div className="flex min-w-0 flex-wrap items-center gap-3">
          <h3 className="font-mono text-sm font-semibold break-all">{m.node}</h3>
          <span
            className="console-state capitalize"
            data-tone={
              m.phase === "pending" || m.phase === "draining"
                ? "wait"
                : m.phase === "active"
                  ? "ok"
                  : "neutral"
            }
          >
            {membershipLabel(m)}
          </span>
          <span className="text-xs capitalize text-muted-foreground">
            {canceled(m) || m.phase === "expired" || m.phase === "invited" ? "Invited as " : ""}
            {m.role}
          </span>
          <Connection connected={connected} />
        </div>
        <div className="flex flex-wrap gap-2">
          {buttons.map((action) => (
            <Button
              size="sm"
              key={action}
              variant={action === "revoke" ? "ghost" : "outline"}
              className={action === "revoke" ? "text-destructive" : ""}
              onClick={() => open({ member: m, action })}
            >
              {m.phase === "invited" ? "Cancel invitation" : actions[action][0]}
            </Button>
          ))}
          {!buttons.length && (
            <Button
              size="sm"
              variant="outline"
              disabled={!network}
              onClick={() => open({ invite: m.node, role: m.role })}
            >
              Invite again
            </Button>
          )}
          <RemoveButton node={m.node} member={m} network={network} open={remove} />
        </div>
      </div>
      <div className="mt-3 flex flex-wrap gap-x-6 gap-y-2 border-t pt-3 text-[13px] text-muted-foreground">
        {hosted && hosted.length > 0 && (
          <span className="break-all">Hosts {hosted.map((x) => x.mount).join(", ")}</span>
        )}
        {m.phase === "invited" ? (
          <span>Claim by {time(m.expires)}</span>
        ) : canceled(m) ? (
          <span>
            {connected
              ? "This peer connects independently. It never claimed the invitation."
              : "This invitation was never claimed."}
          </span>
        ) : m.phase === "revoked" ? (
          <span>
            {connected
              ? "Credential revoked. Peer still connected. Check transport access."
              : "Credential revoked"}
          </span>
        ) : (
          m.phase !== "expired" && (
            <>
              <span>
                Agent ·{" "}
                <strong className="font-medium text-foreground">
                  {m.fresh ? m.mode : m.seen ? "Stale" : "Awaiting report"}
                </strong>
              </span>
              <span>
                Local listeners ·{" "}
                <strong className="font-medium text-foreground">
                  {m.fresh ? (m.listeners ?? "Unknown") : "Unknown"}
                </strong>
              </span>
              {m.seen && <span>Last report · {time(m.seen)}</span>}
            </>
          )
        )}
      </div>
    </article>
  )
}

type Removal = {
  node: string
  member_id: number | null
  revision: number | null
  mounts: string[]
  record_only: boolean
  listeners: number | null
}

function RemoveButton({
  node,
  member,
  network,
  open,
}: {
  node: string
  member?: Member
  network: Overview["network"]
  open: (target: Removal) => void
}) {
  const mounts = network?.mounts.filter((m) => m.owner === node).map((m) => m.mount) ?? []
  const recordOnly =
    !!network &&
    !!member &&
    (canceled(member) || member.phase === "expired" || member.phase === "invited") &&
    !network.peers.some((p) => p.node === node) &&
    !mounts.length
  const label = recordOnly ? "Remove record" : "Remove node"
  return (
    <Button
      size="sm"
      variant="outline"
      className="text-destructive"
      disabled={!network || network.node === node}
      aria-label={label + " " + node}
      onClick={() =>
        open({
          node,
          member_id: member?.id ?? null,
          revision: member?.revision ?? null,
          mounts,
          record_only: recordOnly,
          listeners: member?.fresh ? member.listeners : null,
        })
      }
    >
      {label}
    </Button>
  )
}

function RemovalDialog({
  target,
  unavailable,
  close,
  done,
}: {
  target: Removal
  unavailable: boolean
  close: () => void
  done: () => void
}) {
  const { post } = useSession()
  const [name, setName] = useState("")
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState("")
  const { listeners, ...body } = target
  const disabled = busy || unavailable || (!body.record_only && name !== body.node)
  async function submit() {
    if (disabled) return
    setBusy(true)
    setError("")
    try {
      await post("/api/cluster/remove", body)
      done()
    } catch (e) {
      setError(e instanceof Error ? e.message : "Could not remove this node.")
      setBusy(false)
    }
  }
  return (
    <Dialog
      open
      onOpenChange={(open) => {
        if (!open && !busy) close()
      }}
    >
      <DialogContent
        className="grid-cols-1"
        showCloseButton={!busy}
        title={body.record_only ? "Remove invitation record?" : "Remove node from fleet?"}
        description={
          body.record_only
            ? "Discard the unused invitation and keep its activity history."
            : "The gateway will disconnect this peer and stop retrying. Its agent will lose access. Rejoining requires a new invitation and approval."
        }
      >
        <div className="rounded-lg bg-muted p-3 text-sm">
          <p className="font-mono break-all select-all">{body.node}</p>
          {!body.record_only && (
            <>
              <p className="mt-2">Local listeners · {listeners ?? "Unknown"}</p>
              <p className="break-all">
                Hosted mounts · {body.mounts.length ? body.mounts.join(", ") : "None observed"}
              </p>
            </>
          )}
        </div>
        {!body.record_only && (
          <>
            <p className="text-sm text-warning">
              Streams may stop or switch to a fallback. Drain traffic and move sources first if needed.
            </p>
            <p className="text-sm text-muted-foreground">
              The host and its files stay in place. Retire the service and withdraw network access separately.
            </p>
            <label className="grid gap-2 text-sm font-medium">
              Type the node name to confirm
              <Input
                autoComplete="off"
                spellCheck={false}
                value={name}
                onChange={(e) => setName(e.target.value)}
              />
            </label>
          </>
        )}
        {(error || unavailable) && (
          <ErrorFlash message={error || "Refresh cluster data before continuing."} />
        )}
        <DialogFooter>
          <Button variant="outline" disabled={busy} onClick={close}>
            Cancel
          </Button>
          <Button variant="destructive" disabled={disabled} onClick={submit}>
            {busy ? "Removing…" : body.record_only ? "Remove record" : "Remove node"}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  )
}

function MembershipDialog({
  prompt,
  close,
  refresh,
  unavailable,
}: {
  prompt: Prompt
  close: () => void
  refresh: () => Promise<void>
  unavailable: boolean
}) {
  const { post } = useSession()
  const change = "member" in prompt ? prompt : null
  const [node, setNode] = useState("invite" in prompt ? prompt.invite : prompt.member.node)
  const [role, setRole] = useState<Role>(
    change?.member.role ?? ("role" in prompt ? (prompt.role ?? "edge") : "edge"),
  )
  const [ticket, setTicket] = useState<Ticket | null>(null)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState("")
  const [copy, setCopy] = useState("Copy token")
  const [commandLabel, setCommandLabel] = useState("Copy command")
  const [code, setCode] = useState("")
  const paired = "invite" in prompt && prompt.paired
  const origin = "https://" + window.location.host
  const command =
    ticket?.sha256 &&
    /^[a-f0-9]{64}$/.test(ticket.sha256) &&
    /^https:\/\/[a-zA-Z0-9.-]+(:[0-9]+)?$/.test(origin)
      ? `(set -e; f=$(mktemp); trap 'rm -f "$f"' EXIT; curl -fsS ${origin}/api/edge/installer -o "$f"; echo "${ticket.sha256}  $f" | sha256sum -c -; sudo python3 "$f" ${origin} --apply --connect${role === "edge" ? "" : " --manage"})`
      : ""
  const cancelInvite = change?.member.phase === "invited"
  const label = cancelInvite ? "Cancel invitation" : change ? actions[change.action][0] : "Create invitation"
  async function submit() {
    if (busy || unavailable || ticket) return
    setBusy(true)
    setError("")
    try {
      if (change) {
        await post("/api/cluster/" + change.member.id + "/" + change.action, {
          revision: change.member.revision,
          ...(code ? { code } : {}),
        })
        close()
      } else {
        setTicket(
          await post<Ticket>("/api/cluster/invite", {
            node: node.trim(),
            role,
            ...(paired ? { paired } : {}),
          }),
        )
      }
    } catch (e) {
      setError(e instanceof Error ? e.message : "Could not save the change.")
    } finally {
      setBusy(false)
      void refresh()
    }
  }
  return (
    <Dialog
      open
      onOpenChange={(open) => {
        if (!open && !busy) close()
      }}
    >
      <DialogContent
        className="grid-cols-1"
        showCloseButton={!busy}
        title={
          ticket
            ? "Invitation ready"
            : cancelInvite
              ? "Cancel invitation?"
              : change
                ? label + " node?"
                : paired
                  ? "Connect device"
                  : "Invite a node"
        }
        description={
          ticket
            ? "Share this single-use token privately. You can only see it once."
            : change
              ? cancelInvite
                ? "Invalidate the unused invitation. Any independent peer connection stays open."
                : actions[change.action][1]
              : "Enter the exact Erlang node name. The node needs its own network access and distribution credentials."
        }
      >
        {ticket ? (
          <>
            <div className="text-sm">
              <div className="font-mono break-all">{ticket.node}</div>
              <div className="text-muted-foreground">Expires {time(ticket.expires)}</div>
            </div>
            {paired && <span className="text-sm font-medium">Single-use invitation</span>}
            <code className="rounded-lg bg-muted p-3 text-sm break-all select-all">{ticket.token}</code>
            <p className="text-sm text-muted-foreground">
              {paired ? (
                "Run this on the Linux host with systemd and its local transport settings ready."
              ) : (
                <>
                  Start the node with <code>STATION_MANAGED_ROLE={role}</code>. Run the agent on the node host
                  with its local admin password in <code>STATION_ADMIN_PASSWORD</code>. Adjust the port and
                  private state directory as needed.
                </>
              )}
            </p>
            <code className="rounded-lg border p-3 text-xs wrap-anywhere select-all">
              {paired ? (
                command || "Use a supported HTTPS Console address."
              ) : (
                <>
                  python3 scripts/station-edge.py https://{window.location.host} --port 9101 --state
                  /var/lib/station-agent/edge.json --claim
                </>
              )}
            </code>
            <p className="text-sm text-muted-foreground">
              Paste the token at the hidden prompt, then return here to approve.
              {paired && " Enter the eight digits printed by the device."}
            </p>
            <DialogFooter>
              {command && (
                <Button
                  variant="outline"
                  onClick={async () => {
                    try {
                      await navigator.clipboard.writeText(command)
                      setCommandLabel("Command copied")
                    } catch {
                      setCommandLabel("Select command manually")
                    }
                  }}
                >
                  <Copy />
                  {commandLabel}
                </Button>
              )}
              <Button variant="outline" onClick={close}>
                Done
              </Button>
              <Button
                onClick={async () => {
                  try {
                    await navigator.clipboard.writeText(ticket.token)
                    setCopy("Copied")
                  } catch {
                    setCopy("Select and copy manually")
                  }
                }}
              >
                <Copy />
                {copy}
              </Button>
            </DialogFooter>
          </>
        ) : (
          <>
            <form
              id="membership"
              className="space-y-3"
              onSubmit={(e) => {
                e.preventDefault()
                void submit()
              }}
            >
              {change ? (
                <>
                  <p className="break-all rounded-lg bg-muted p-3 font-mono text-sm">{node}</p>
                  <p className="text-sm">
                    <strong className="capitalize">{role}</strong> · {roles[role]}
                  </p>
                  {change.member.paired && change.action === "approve" && (
                    <label className="grid gap-2 text-sm">
                      Pairing code from device
                      <Input
                        value={code}
                        onChange={(e) => setCode(e.target.value)}
                        inputMode="numeric"
                        maxLength={8}
                        required
                        pattern="[0-9]{8}"
                        autoComplete="off"
                      />
                    </label>
                  )}
                  {!cancelInvite && role !== "edge" && change.action === "revoke" && (
                    <p className="text-sm text-warning">
                      Other nodes will lose access to this node’s sources.
                    </p>
                  )}
                  {role === "hybrid" && change.action === "drain" && (
                    <p className="text-sm">Other nodes will still serve this node’s sources.</p>
                  )}
                </>
              ) : (
                <>
                  <label className="grid gap-2 text-sm font-medium">
                    Node name
                    {paired && (
                      <span className="font-normal text-muted-foreground">
                        Use the exact name and role from the Linux host. Prepare distribution TLS and the
                        local transport profile before installation.
                      </span>
                    )}
                    <Input
                      required
                      autoFocus
                      value={node}
                      onChange={(e) => setNode(e.target.value)}
                      placeholder={paired ? "studio@studio" : "edge@radio.example.com"}
                      pattern={/[A-Za-z0-9_\-]{1,64}@[A-Za-z0-9][A-Za-z0-9.\-]{0,126}/.source}
                      title="Use a node name such as edge@radio.example.com"
                    />
                  </label>
                  <fieldset className="space-y-2">
                    <legend className="text-sm font-medium">Node role</legend>
                    {(Object.keys(roles) as Role[]).map((r) => (
                      <label
                        key={r}
                        className="flex cursor-pointer items-center gap-3 rounded-lg border p-3 text-sm has-checked:border-primary"
                      >
                        <input
                          type="radio"
                          name="role"
                          value={r}
                          checked={role === r}
                          onChange={() => setRole(r)}
                        />
                        <span>
                          <strong className="block capitalize">{r}</strong>
                          <span className="text-muted-foreground">{roles[r]}</span>
                        </span>
                      </label>
                    ))}
                  </fieldset>
                </>
              )}
              {(error || unavailable) && (
                <ErrorFlash message={error || "Refresh cluster data before continuing."} />
              )}
            </form>
            <DialogFooter>
              <Button variant="outline" disabled={busy} onClick={close}>
                Cancel
              </Button>
              <Button
                type="submit"
                form="membership"
                disabled={busy || unavailable}
                variant={change?.action === "revoke" ? "destructive" : "default"}
              >
                {busy ? "Saving…" : label}
              </Button>
            </DialogFooter>
          </>
        )}
      </DialogContent>
    </Dialog>
  )
}
