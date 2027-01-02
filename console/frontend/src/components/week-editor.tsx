import { useState } from "react"
import { Input } from "@/components/ui/input"
import { Button } from "@/components/ui/button"
const days = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
type Entry = { type: string; value: string }
type Slot = { order?: "shuffle" | "sorted"; start: string; label?: string; entries: Entry[] }
type Week = {
  daily: Slot[]
  weekly?: Record<string, Slot[]>
  timezone: string
  playlist: string
  enabled?: boolean
  public?: boolean
}
const selectStyle = "w-36 rounded-md border px-3 py-2"
export function WeekEditor({
  text,
  update,
  remote,
}: {
  remote?: boolean
  text: string
  update: (value: string) => void
}) {
  const [day, select] = useState("daily")
  let week: Week
  try {
    week = JSON.parse(text)
    if (
      !Array.isArray(week.daily) ||
      typeof week.playlist !== "string" ||
      typeof week.timezone !== "string" ||
      (week.weekly !== undefined &&
        (!week.weekly ||
          typeof week.weekly !== "object" ||
          Array.isArray(week.weekly) ||
          Object.keys(week.weekly).some((key) => !days.includes(key)))) ||
      [week.daily, ...Object.values(week.weekly ?? {})].some(
        (list) =>
          !Array.isArray(list) ||
          list.some(
            (s) =>
              !s ||
              typeof s.start !== "string" ||
              (s.order !== undefined && s.order !== "sorted" && s.order !== "shuffle") ||
              (s.label !== undefined && typeof s.label !== "string") ||
              !Array.isArray(s.entries) ||
              s.entries.some((e: Entry) => !e || typeof e.type !== "string" || typeof e.value !== "string"),
          ),
      )
    )
      throw new Error()
  } catch {
    return <p role="alert">Check the schedule JSON to enable visual editing.</p>
  }
  const slots = week.weekly?.[day] ?? week.daily
  function patch(changes: Partial<Week>) {
    update(JSON.stringify({ ...week, ...changes }, null, 2))
  }
  function change(next: Slot[]) {
    patch(day === "daily" ? { daily: next } : { weekly: { ...week.weekly, [day]: next } })
  }
  function set(i: number, slot: Slot) {
    change(slots.map((s, j) => (j === i ? slot : s)))
  }
  return (
    <div className="grid gap-4 text-sm">
      <div className="grid gap-3 sm:grid-cols-2">
        <label className="grid gap-1">
          Playlist
          <Input value={week.playlist} onChange={(e) => patch({ playlist: e.target.value })} />
        </label>
        <label className="grid gap-1">
          Time zone
          <Input
            value={week.timezone}
            placeholder="UTC"
            onChange={(e) => patch({ timezone: e.target.value })}
          />
        </label>
        <label>
          <input
            type="checkbox"
            checked={week.enabled ?? false}
            onChange={(e) => patch({ enabled: e.target.checked })}
          />{" "}
          Run automatically
        </label>
        {!remote && (
          <label>
            <input
              type="checkbox"
              checked={week.public ?? false}
              onChange={(e) => patch({ public: e.target.checked })}
            />{" "}
            Publish labels and recent titles
          </label>
        )}
      </div>
      <div className="week-days console-segments">
        {["daily", ...days].map((key) => {
          const count = (key === "daily" ? week.daily : week.weekly?.[key])?.length
          return (
            <button
              key={key}
              aria-pressed={key === day}
              className="rounded-md py-2 font-medium capitalize hover:bg-accent"
              onClick={() => select(key)}
            >
              {key}
              <span className="block text-xs normal-case opacity-80">
                {count == null ? "Daily" : count + (count === 1 ? " slot" : " slots")}
              </span>
            </button>
          )
        })}
      </div>
      {day !== "daily" &&
        (week.weekly?.[day] ? (
          <Button
            className="justify-self-start"
            variant="outline"
            onClick={() => {
              const weekly = { ...week.weekly }
              delete weekly[day]
              patch({ weekly })
            }}
          >
            Restore daily schedule
          </Button>
        ) : (
          <p>Following the daily schedule. Editing creates a separate schedule for this day.</p>
        ))}
      {slots.map((s, i) => (
        <div key={i} className="grid gap-3 border-l-2 border-link pl-3 sm:pl-4">
          <div className="flex flex-wrap gap-2">
            <Input
              className="w-36 font-mono"
              type="time"
              aria-label="Program start"
              value={s.start}
              onChange={(e) => set(i, { ...s, start: e.target.value })}
            />
            <Input
              className="min-w-36 flex-1"
              aria-label="Program label"
              placeholder="Program label"
              value={s.label ?? ""}
              onChange={(e) => set(i, { ...s, label: e.target.value })}
            />
            <select
              aria-label="Playback order"
              className="rounded-md border px-3 py-2"
              value={s.order ?? ""}
              onChange={(e) =>
                set(i, {
                  ...s,
                  order:
                    e.target.value === "sorted"
                      ? "sorted"
                      : e.target.value === "shuffle"
                        ? "shuffle"
                        : undefined,
                })
              }
            >
              <option value="">Keep current order</option>
              <option value="shuffle">Shuffle albums</option>
              <option value="sorted">Sorted</option>
            </select>
            <Button
              variant="ghost"
              disabled={slots.length === 1}
              onClick={() => change(slots.filter((_, j) => j !== i))}
            >
              Remove slot
            </Button>
          </div>
          {s.entries.map((entry, j) => {
            function edit(changes: Partial<Entry>) {
              set(i, { ...s, entries: s.entries.map((v, k) => (k === j ? { ...v, ...changes } : v)) })
            }
            return (
              <div key={j} className="flex flex-wrap gap-2">
                <select
                  className={selectStyle}
                  aria-label="Selector"
                  value={entry.type}
                  onChange={(e) => edit({ type: e.target.value })}
                >
                  {["artist", "album", "genre", "folder", "track"].map((t) => (
                    <option key={t}>{t}</option>
                  ))}
                </select>
                <Input
                  className="min-w-32 flex-1"
                  aria-label="Selector value"
                  value={entry.value}
                  onChange={(e) => edit({ value: e.target.value })}
                />
                {s.entries.length > 1 && (
                  <Button
                    variant="ghost"
                    onClick={() => set(i, { ...s, entries: s.entries.filter((_, k) => j !== k) })}
                  >
                    Remove
                  </Button>
                )}
              </div>
            )
          })}
          <Button
            variant="outline"
            className="justify-self-start"
            onClick={() => set(i, { ...s, entries: [...s.entries, { type: "genre", value: "" }] })}
          >
            Add selector
          </Button>
        </div>
      ))}
      <Button
        variant="secondary"
        onClick={() => change([...slots, { start: "", label: "", entries: [{ type: "genre", value: "" }] }])}
      >
        Add time slot
      </Button>
    </div>
  )
}
