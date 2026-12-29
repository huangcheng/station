import { createFileRoute, Link } from "@tanstack/react-router"
import { useEffect, useState } from "react"
export const Route = createFileRoute("/availability")({ component: Availability })
type Report = {
  at: number | null
  status: string
  probes: number
  days: { end: number; samples: number; healthy: number | null }[]
}
function Availability() {
  const [data, setData] = useState<Report | null>(null)
  const [error, setError] = useState(false)
  useEffect(() => {
    const cancel = new AbortController()
    let timer: ReturnType<typeof setTimeout>
    async function refresh() {
      try {
        const response = await fetch("/api/availability", {
          credentials: "omit",
          cache: "no-store",
          signal: AbortSignal.any([cancel.signal, AbortSignal.timeout(9000)]),
        })
        if (!response.ok) throw new Error()
        const value = await response.json()
        if (!Array.isArray(value.days)) throw new Error()
        setData(value)
        setError(false)
      } catch {
        if (!cancel.signal.aborted) setError(true)
      }
      if (!cancel.signal.aborted) timer = setTimeout(refresh, 30000)
    }
    void refresh()
    return () => {
      cancel.abort()
      clearTimeout(timer)
    }
  }, [])
  return (
    <main className="mx-auto max-w-3xl space-y-8 px-5 py-12">
      <Link to="/" className="flex items-center gap-3 font-semibold">
        <img src="/favicon.svg" width="36" alt="" /> Station FM
      </Link>
      <header className="studio-cover rounded-3xl p-7 text-white">
        <p className="text-xs tracking-widest text-orange-200 uppercase">Station availability</p>
        <h1 role="status" className="my-3 font-serif text-4xl">
          {error ? "Updates unavailable" : (data?.status ?? "Checking…")}
        </h1>
        <p className="text-sm">
          {data?.at
            ? "Last check · " + new Date(data.at * 1000).toLocaleString()
            : "Waiting for observations"}
        </p>
      </header>
      {data && (
        <section>
          <h2 className="font-serif text-2xl">Last seven days</h2>
          <p className="my-3 text-sm text-muted-foreground">
            Healthy checks per 24-hour window ending at the time shown. Monitoring covers the gateway and{" "}
            {data.probes} audio probes. Gaps between checks are unmeasured.
          </p>
          {data.days.map((d) => (
            <div
              key={d.end}
              className="grid grid-cols-[7rem_1fr_4rem] items-center gap-3 border-b py-4 text-sm"
            >
              <span>
                {new Date(d.end * 1000).toLocaleDateString(undefined, { month: "short", day: "numeric" })}
                <small className="block text-muted-foreground">{d.samples} checks</small>
              </span>
              <div className="h-3 overflow-hidden rounded-full bg-muted">
                {d.healthy !== null && (
                  <div
                    className="h-full rounded-full bg-success"
                    style={{ width: (100 * d.healthy) / d.samples + "%" }}
                  />
                )}
              </div>
              <span className="text-right tabular-nums">
                {d.healthy === null ? "—" : ((100 * d.healthy) / d.samples).toFixed(1) + "%"}
              </span>
            </div>
          ))}
        </section>
      )}
      <Link to="/" className="text-link">
        Return to radio
      </Link>
    </main>
  )
}
