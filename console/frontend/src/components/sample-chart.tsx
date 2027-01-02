import { useMemo, useState } from "react"

type Sample = { at: number; value: number | null }

const clock = new Intl.DateTimeFormat("en-GB", { timeStyle: "medium" })
const datedClock = new Intl.DateTimeFormat("en-GB", {
  day: "numeric",
  month: "short",
  hour: "2-digit",
  minute: "2-digit",
  second: "2-digit",
})

/** One column per observation. Missing values leave a gap, zero has a baseline mark. */
export function SampleChart({
  samples,
  label,
  unit,
  compact,
}: {
  samples: Sample[]
  label: string
  unit: string
  compact?: boolean
}) {
  const [cursor, setCursor] = useState<number | null>(null)

  const width = Math.max(samples.length, 30)
  const offset = width - samples.length
  const { ticks, bars, peak } = useMemo(() => {
    const peak = Math.max(0, ...samples.map((s) => s.value ?? 0))
    const ticks = samples.map(({ value }, i) =>
      value === null ? "" : `M${i + offset + 0.5} 101V${99 - (value / Math.max(1, peak)) * 98}`,
    )
    return { ticks, bars: ticks.join(""), peak }
  }, [samples, offset])
  if (!samples.length) return <p className="py-4 text-sm text-muted-foreground">No recorded counts yet.</p>
  const first = samples[0].at,
    last = samples[samples.length - 1].at
  const formatter =
    new Date(first * 1000).toDateString() === new Date(last * 1000).toDateString() ? clock : datedClock
  const stamp = (at: number) => formatter.format(at * 1000)
  const index = Math.min(cursor ?? samples.length - 1, samples.length - 1)
  const current = samples[index]
  const value = current.value == null ? "Unavailable" : current.value.toLocaleString() + " " + unit
  return (
    <figure aria-label={label}>
      <figcaption className="mb-2 flex flex-wrap items-baseline justify-between gap-1 text-xs text-muted-foreground">
        <span>
          {label} · {samples.length} {samples.length === 1 ? "sample" : "samples"}
        </span>
        <span className="font-mono text-foreground">
          {stamp(current.at)} · {value}
        </span>
      </figcaption>
      <div className="grid grid-cols-[auto_1fr] gap-x-2 font-mono text-[11px] text-muted-foreground">
        <div className="flex flex-col justify-between text-right" aria-hidden="true">
          <span>{peak || ""}</span>
          <span>0</span>
        </div>
        <div
          className={
            "@container relative border-y focus-within:ring-2 focus-within:ring-ring " +
            (compact ? "h-16" : "h-32")
          }
        >
          <svg
            aria-hidden="true"
            className="h-full w-full"
            viewBox={`0 0 ${width} 101`}
            preserveAspectRatio="none"
          >
            <path
              d={bars}
              stroke="var(--chart-tick)"
              style={{ strokeWidth: `min(3px, ${65 / width}cqi)` }}
              vectorEffect="non-scaling-stroke"
            />
            <path
              d={`M${offset + index + 0.5} 0V101`}
              stroke="var(--link)"
              strokeDasharray="3 3"
              vectorEffect="non-scaling-stroke"
            />
            {current.value !== null && (
              <path d={ticks[index]} stroke="var(--link)" strokeWidth="3" vectorEffect="non-scaling-stroke" />
            )}
          </svg>
          <input
            type="range"
            className="absolute inset-0 h-full w-full cursor-crosshair opacity-0"
            aria-label={label}
            min="0"
            max={samples.length - 1}
            value={index}
            aria-valuetext={stamp(current.at) + " · " + value}
            style={{ left: (offset / width) * 100 + "%", width: (samples.length / width) * 100 + "%" }}
            onChange={(e) => setCursor(e.target.valueAsNumber)}
            onPointerMove={(e) => {
              const rect = e.currentTarget.getBoundingClientRect()
              setCursor(Math.max(0, Math.floor(((e.clientX - rect.left) / rect.width) * samples.length)))
            }}
            onPointerLeave={(e) => {
              if (!e.currentTarget.matches(":focus-visible")) setCursor(null)
            }}
            onBlur={() => setCursor(null)}
          />
        </div>
        <div className="col-start-2 mt-1 flex justify-between gap-2">
          <span>{offset ? "" : stamp(first)}</span>
          <span className="text-right">{stamp(last)}</span>
        </div>
      </div>
    </figure>
  )
}
