import { useEffect, useRef, useState } from "react"
import { AlertTriangle, Music2 } from "lucide-react"

import { useSession } from "@/session"
import type { Draft } from "@/lib/playlists"
import type { Track } from "@/lib/types"

export interface Preview {
  tracks: number
  sample: Track[]
}

/** What the selectors pick, resolved by the station without saving. Updates
 *  a moment after the last edit, so the answer is always the current draft. */
export function usePreview(draft: Draft | null): { preview: Preview | null; busy: boolean } {
  const { post } = useSession()
  const [preview, setPreview] = useState<Preview | null>(null)
  const [busy, setBusy] = useState(false)
  const seq = useRef(0)

  useEffect(() => {
    if (!draft) return
    // a selector with no value yet is not a question the station can answer
    if (draft.entries.some((e) => !e.value.trim())) return
    const n = ++seq.current
    setBusy(true)
    const t = setTimeout(() => {
      post<Preview>("/api/playlists/preview", { order: draft.order, entries: draft.entries })
        .then((p) => {
          if (seq.current === n) setPreview(p)
        })
        .catch(() => {
          // Unresolved is not empty: a station that cannot answer must not
          // read as "nothing to play" and block Save. Only a real empty
          // answer does that.
          if (seq.current === n) setPreview(null)
        })
        .finally(() => {
          if (seq.current === n) setBusy(false)
        })
    }, 400)
    return () => clearTimeout(t)
  }, [draft, post])

  return { preview, busy }
}

/** The panel beside the form: a count, and a sample of what would play. */
export function PreviewPanel({ preview, busy }: { preview: Preview | null; busy: boolean }) {
  const empty = preview !== null && preview.tracks === 0
  return (
    <aside className="flex h-fit flex-col gap-3 rounded-lg border border-border bg-card p-4 lg:sticky lg:top-20">
      <div className="flex items-baseline justify-between gap-2">
        <h2 className="text-[15px] font-semibold">What this plays</h2>
        {busy && <span className="text-xs text-muted-foreground">resolving…</span>}
      </div>

      {preview === null && !busy && (
        <p className="text-[13px] text-muted-foreground">
          Fill in the selectors to see what they pick. Nothing is saved until you ask for it.
        </p>
      )}

      {preview !== null && (
        <>
          <p className={`text-2xl font-semibold tabular-nums ${empty ? "text-warning" : ""}`}>
            {preview.tracks}
            <span className="ml-2 text-sm font-normal text-muted-foreground">
              {preview.tracks === 1 ? "track" : "tracks"}
            </span>
          </p>
          {empty && (
            <p className="flex items-start gap-2 text-[13px] text-warning">
              <AlertTriangle className="mt-0.5 size-3.5 shrink-0" aria-hidden />
              Nothing to play. A playlist with no tracks has no mount.
            </p>
          )}
          {preview.sample.length > 0 && (
            <ul className="flex flex-col gap-2 border-t border-border pt-3">
              {preview.sample.map((t) => (
                <li key={t.ref} className="flex items-start gap-2 text-[13px]">
                  <Music2 className="mt-0.5 size-3.5 shrink-0 text-muted-foreground" aria-hidden />
                  <span className="min-w-0">
                    <span className="block truncate">{t.title ?? t.ref.split("/").pop()}</span>
                    {t.artist && <span className="block truncate text-xs text-muted-foreground">{t.artist}</span>}
                  </span>
                </li>
              ))}
              {preview.tracks > preview.sample.length && (
                <li className="text-xs text-muted-foreground">
                  and {preview.tracks - preview.sample.length} more
                </li>
              )}
            </ul>
          )}
        </>
      )}
    </aside>
  )
}
