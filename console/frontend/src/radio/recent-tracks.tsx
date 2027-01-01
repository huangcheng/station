import { useEffect, useState } from "react"
import { Trash2 } from "lucide-react"

type Track = { title: string; channel?: string; at?: number }

const historyKey = "radio-history"
const historyLimit = 6

function savedTracks(): Track[] {
  try {
    const saved = JSON.parse(localStorage.getItem(historyKey) ?? "[]")
    if (!Array.isArray(saved)) return []
    const tracks: Track[] = []
    for (const value of saved) {
      // Older players stored just the title.
      const entry = typeof value === "string" ? { title: value } : value
      if (typeof entry?.title !== "string" || !entry.title.trim()) continue
      if (tracks.some((track) => track.title === entry.title)) continue
      tracks.push({
        title: entry.title,
        channel: typeof entry.channel === "string" ? entry.channel : undefined,
        at:
          typeof entry.at === "number" && Number.isFinite(new Date(entry.at * 1000).getTime())
            ? entry.at
            : undefined,
      })
      if (tracks.length === historyLimit) break
    }
    return tracks
  } catch {
    return []
  }
}

const clock = new Intl.DateTimeFormat(undefined, { hour: "2-digit", minute: "2-digit" })
const day = new Intl.DateTimeFormat(undefined, { month: "short", day: "numeric" })

export function RecentTracks({ tracks }: { tracks: Track[] }) {
  const today = new Date().toDateString()
  return (
    <ol className="radio-tracks">
      {tracks.map(({ title, channel, at }, index) => {
        const date = at == null ? null : new Date(at * 1000)
        return (
          <li key={at == null ? title : `${at}-${index}`}>
            <span className="radio-record" aria-hidden="true" />
            <span className="radio-track-title">{title}</span>
            {channel && <span className="radio-track-channel">{channel}</span>}
            {date && (
              <time dateTime={date.toISOString()} title={date.toLocaleString()}>
                {date.toDateString() !== today && <span>{day.format(date)}</span>}
                {clock.format(date)}
              </time>
            )}
          </li>
        )
      })}
    </ol>
  )
}

export function RecentlyHeard({ title, channel }: { title?: string; channel?: string }) {
  const [tracks, setTracks] = useState(savedTracks)

  useEffect(() => {
    if (!title || !channel) return
    const track = { title, channel, at: Math.floor(Date.now() / 1000) }
    setTracks((old) => [track, ...old.filter((item) => item.title !== title)].slice(0, historyLimit))
  }, [title, channel])

  useEffect(() => {
    try {
      localStorage.setItem(historyKey, JSON.stringify(tracks))
    } catch {
      // History remains available for this session with storage disabled.
    }
  }, [tracks])

  if (!tracks.length) return null
  return (
    <section className="radio-history" aria-labelledby="heard-heading">
      <div className="radio-directory">
        <h2 id="heard-heading">
          Recently heard <span>{tracks.length}</span>
        </h2>
        <button type="button" onClick={() => setTracks([])}>
          <Trash2 size={15} aria-hidden />
          Clear history
        </button>
      </div>
      <RecentTracks tracks={tracks} />
    </section>
  )
}
