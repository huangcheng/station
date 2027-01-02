import { createFileRoute, Link } from "@tanstack/react-router"
import { Plus, ArrowUpRight } from "lucide-react"
import { useEffect, useRef, useState } from "react"
import { ErrorFlash, Layout, Loading } from "@/components/shell"
import { Button } from "@/components/ui/button"
import { Input } from "@/components/ui/input"
import { useStationQuery } from "@/hooks/use-station-query"
import { useSession } from "@/session"

export const Route = createFileRoute("/_app/console_/routing")({ component: Routing })
type Rule = {
  name: string
  label: string
  primary: string
  standby: string | null
  live: string | null
  starts: number
  ends: number
  enabled: boolean
  revision: number
}
type Data = {
  rules: (Rule & {
    reason: string
    selected: string | null
    recovery?: { owner: string; target: string | null; reason: string } | null
  })[]
  known: string[]
  online: boolean
  available: boolean
}
const empty: Rule = {
  name: "",
  label: "",
  primary: "",
  standby: null,
  live: null,
  starts: 0,
  ends: 0,
  enabled: false,
  revision: 0,
}
function local(seconds: number) {
  if (!seconds) return ""
  const d = new Date(seconds * 1000)
  return new Date(d.getTime() - 60000 * d.getTimezoneOffset()).toISOString().slice(0, 16)
}
function Routing() {
  const { data, error, refresh } = useStationQuery<Data>("/api/routes", {
    intervalMs: 10000,
    pauseWhenHidden: true,
  })
  const { put } = useSession()
  const [draft, edit] = useState<Rule | null>(null)
  const [busy, setBusy] = useState(false)
  const [message, notify] = useState("")
  const rule = draft ?? empty
  const editor = useRef<HTMLFormElement>(null)
  const editing = draft !== null
  useEffect(() => {
    if (editing) editor.current?.focus()
  }, [editing])
  async function save() {
    if (
      !window.confirm(
        rule.enabled
          ? "Publish this routing policy for everyone listening to " + rule.label + "?"
          : "Save this channel offline? It will be unavailable to routed listeners.",
      )
    )
      return
    setBusy(true)
    try {
      await put("/api/routes", rule)
      await refresh()
      edit(null)
      notify("Routing saved")
    } catch (e) {
      notify(e instanceof Error ? e.message : "Save failed")
    } finally {
      setBusy(false)
    }
  }
  return (
    <Layout
      title="Routing"
      actions={
        <Button
          onClick={() => {
            edit(empty)
            notify("")
          }}
          disabled={!data?.available || busy || editing}
        >
          <Plus /> New channel
        </Button>
      }
    >
      {error ? (
        <ErrorFlash message={error} />
      ) : !data ? (
        <Loading />
      ) : !data.available ? (
        <p>Configure persistent storage before publishing channels.</p>
      ) : (
        <>
          {!data.online && <ErrorFlash message="Gateway unavailable. Last known selections may be stale." />}
          {data.rules.length > 0 && (
            <section className="console-panel console-rows">
              {data.rules.map((item) => (
                <article key={item.name}>
                  <div className="flex flex-wrap items-center justify-between gap-2">
                    <div className="min-w-0">
                      <h2 className="text-lg font-semibold break-all">{item.label}</h2>
                      <p className="mt-1 text-sm break-all text-muted-foreground">
                        {item.reason} · {item.selected ?? "Off air"}
                      </p>
                    </div>
                    <div className="flex items-center gap-4">
                      {item.enabled && (
                        <Link
                          className="inline-flex items-center gap-1 text-sm text-link"
                          to="/listen/$channel"
                          params={{ channel: "~" + item.name }}
                        >
                          Open player <ArrowUpRight size={14} />
                        </Link>
                      )}
                      <Button
                        size="sm"
                        variant="outline"
                        disabled={busy || editing}
                        onClick={() => {
                          edit(item)
                          notify("")
                        }}
                      >
                        Edit
                      </Button>
                    </div>
                  </div>
                  <dl className="route-sources">
                    {(["primary", "standby", "live"] as const).map((key) => (
                      <div
                        key={key}
                        data-selected={data.online && !!item[key] && item.selected === item[key]}
                      >
                        <dt>{key === "live" ? "Live DJ" : key}</dt>
                        <dd>{item[key] || "—"}</dd>
                      </div>
                    ))}
                  </dl>
                  {data.online && item.enabled && item.recovery && (
                    <p className="mt-3 text-sm">
                      If sources on <code>{item.recovery.owner}</code> stop, new requests{" "}
                      {item.recovery.target ? (
                        <>
                          can use <strong>{item.recovery.target}</strong> ({item.recovery.reason}).
                        </>
                      ) : (
                        <span className="text-warning">have no independent source.</span>
                      )}
                    </p>
                  )}
                  {item.live && (
                    <p className="mt-2 text-xs break-all">
                      {item.live} · {new Date(item.starts * 1000).toLocaleString()} –{" "}
                      {new Date(item.ends * 1000).toLocaleString()}
                    </p>
                  )}
                </article>
              ))}
            </section>
          )}
          {!data.rules.length && !draft && (
            <div className="console-panel">
              <h2>No channels yet</h2>
              <p className="mt-2 max-w-xl text-sm text-muted-foreground">
                Give a public channel one stable address. When the primary disappears, the player can
                reconnect to an independent standby.
              </p>
            </div>
          )}
          {draft && (
            <form
              ref={editor}
              tabIndex={-1}
              aria-label="Channel settings"
              className="console-panel grid gap-4 text-sm sm:grid-cols-2"
              onSubmit={(e) => {
                e.preventDefault()
                void save()
              }}
            >
              <h2 className="text-lg font-semibold sm:col-span-2">
                {rule.revision ? "Edit channel" : "New channel"}
              </h2>
              <label className="grid gap-2">
                Channel ID
                <Input
                  required
                  disabled={!!rule.revision}
                  placeholder="city-fm"
                  value={rule.name}
                  onChange={(e) => edit({ ...rule, name: e.target.value })}
                  pattern="[a-z0-9][a-z0-9\-]{0,31}"
                />
              </label>
              <label className="grid gap-2">
                Public name
                <Input
                  required
                  maxLength={80}
                  value={rule.label}
                  onChange={(e) => edit({ ...rule, label: e.target.value })}
                />
              </label>
              <datalist id="mounts">
                {data.known.map((m) => (
                  <option key={m} value={m} />
                ))}
              </datalist>
              {(["primary", "standby", "live"] as const).map((key) => (
                <label key={key} className="grid gap-2">
                  {key === "live" ? "Live DJ mount" : key === "primary" ? "Primary mount" : "Standby mount"}
                  <Input
                    list="mounts"
                    required={key === "primary"}
                    placeholder={key === "primary" ? "/main" : "Optional"}
                    value={rule[key] ?? ""}
                    onChange={(e) => edit({ ...rule, [key]: e.target.value || null })}
                  />
                </label>
              ))}
              <div className="self-end text-xs text-muted-foreground">
                Choose distinct, visible mounts. An unavailable live source falls back to the regular program.
              </div>
              {rule.live && (
                <>
                  {(["starts", "ends"] as const).map((k) => (
                    <label key={k} className="grid min-w-0 gap-2">
                      {k === "starts" ? "Start" : "End"} · local time
                      <Input
                        type="datetime-local"
                        required
                        value={local(rule[k])}
                        onChange={(e) => edit({ ...rule, [k]: Date.parse(e.target.value) / 1000 || 0 })}
                      />
                    </label>
                  ))}
                  <div className="flex flex-wrap gap-2 sm:col-span-2">
                    <Button
                      type="button"
                      variant="outline"
                      onClick={() => {
                        const starts = Math.floor(Date.now() / 1000)
                        edit({ ...rule, starts, ends: starts + 3600 })
                      }}
                    >
                      Set next hour
                    </Button>
                    <Button
                      type="button"
                      variant="outline"
                      onClick={() => edit({ ...rule, live: null, starts: 0, ends: 0 })}
                    >
                      Clear takeover
                    </Button>
                  </div>
                </>
              )}
              <label className="flex items-center gap-2 sm:col-span-2">
                <input
                  type="checkbox"
                  checked={rule.enabled}
                  onChange={(e) => edit({ ...rule, enabled: e.target.checked })}
                />{" "}
                Publish in Station Radio
              </label>
              <div className="flex gap-3 sm:col-span-2">
                <Button disabled={busy}>Save routing</Button>
                <Button type="button" variant="outline" disabled={busy} onClick={() => edit(null)}>
                  Cancel
                </Button>
              </div>
            </form>
          )}
          <p role="status" className="text-sm empty:hidden">
            {message}
          </p>
          <p className="text-sm text-muted-foreground">
            Routed players reconnect on a source change. Direct mount listeners follow their Icecast fallback
            settings. Review changes in{" "}
            <Link className="text-link" to="/console/operations">
              Operations
            </Link>
            .
          </p>
        </>
      )}
    </Layout>
  )
}
