import { useEffect, useState } from "react"
import { ArrowDown, ArrowUp, Trash2 } from "lucide-react"

import { Button } from "@/components/ui/button"
import { Input } from "@/components/ui/input"
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select"
import { useSession } from "@/session"
import { SELECTOR_TYPES, type Draft } from "@/lib/playlists"
import type { Selector, SelectorType } from "@/lib/types"

/** The library's values for a type of selector, loaded once. */
function useLibraryValues(type: SelectorType): { list: string[]; path: string[] } {
  const { get } = useSession()
  const [values, setValues] = useState<string[]>([])
  const [roots, setRoots] = useState<string[]>([])
  useEffect(() => {
    if (type === "genre" || type === "artist" || type === "album") {
      void get<string[]>(`/api/library/${type === "album" ? "albums" : type + "s"}`).then(setValues, () => setValues([]))
    }
    if (type === "folder") void get<{ roots: string[] }>("/api/library/roots").then((r) => setRoots(r.roots), () => setRoots([]))
  }, [type, get])
  return { list: values, path: roots }
}

/** One selector row: a type, and a value chosen the way the type asks. */
export function SelectorPicker({
  selector,
  onChange,
  onRemove,
  onMove,
  canMoveUp,
  canMoveDown,
}: {
  selector: Selector
  onChange: (s: Selector) => void
  onRemove: () => void
  onMove: (dir: -1 | 1) => void
  canMoveUp: boolean
  canMoveDown: boolean
}) {
  const { list, path } = useLibraryValues(selector.type)
  const { get } = useSession()
  const [query, setQuery] = useState("")
  const [hits, setHits] = useState<{ ref: string; title: string | null; artist: string | null }[]>([])

  // a track is found by searching, then picked
  useEffect(() => {
    if (selector.type !== "track" || query.length < 2) return setHits([])
    const t = setTimeout(() => {
      void get<typeof hits>(`/api/library/tracks?q=${encodeURIComponent(query)}`).then(setHits, () => setHits([]))
    }, 250)
    return () => clearTimeout(t)
  }, [selector.type, query, get])

  const kind = SELECTOR_TYPES.find((t) => t.type === selector.type)!

  return (
    <div className="flex flex-wrap items-center gap-2 rounded-lg border border-border bg-card p-3">
      <Select value={selector.type} onValueChange={(t) => onChange({ type: t as SelectorType, value: "" })}>
        <SelectTrigger className="w-32" aria-label="Selector type">
          <SelectValue />
        </SelectTrigger>
        <SelectContent>
          {SELECTOR_TYPES.map((t) => (
            <SelectItem key={t.type} value={t.type}>
              {t.label}
            </SelectItem>
          ))}
        </SelectContent>
      </Select>

      {kind.needs === "value" && (
        <Select value={selector.value || undefined} onValueChange={(v) => onChange({ ...selector, value: v })}>
          <SelectTrigger className="w-64" aria-label={`${kind.label} value`}>
            <SelectValue placeholder={`Choose a ${kind.label.toLowerCase()}`} />
          </SelectTrigger>
          <SelectContent>
            {list.length === 0 && (
              <div className="px-3 py-2 text-sm text-muted-foreground">
                No {kind.label.toLowerCase()}s in this library. Pick a folder instead.
              </div>
            )}
            {list.map((v) => (
              <SelectItem key={v} value={v}>
                {v}
              </SelectItem>
            ))}
          </SelectContent>
        </Select>
      )}

      {kind.needs === "path" && (
        <Input
          className="w-64 font-mono text-xs"
          aria-label="Folder value"
          list="station-roots"
          placeholder="/srv/music/album"
          value={selector.value}
          onChange={(e) => onChange({ ...selector, value: e.target.value })}
        />
      )}
      {kind.needs === "path" && (
        <datalist id="station-roots">
          {path.map((r) => (
            <option key={r} value={r} />
          ))}
        </datalist>
      )}

      {kind.needs === "search" && selector.value === "" && (
        <Input
          className="w-64"
          aria-label="Track search"
          placeholder="Search the library"
          value={query}
          onChange={(e) => setQuery(e.target.value)}
        />
      )}
      {kind.needs === "search" && selector.value !== "" && (
        <span className="flex min-w-0 items-center gap-2 text-sm">
          <span className="truncate">{selector.value.split("/").pop()}</span>
          <button
            type="button"
            className="shrink-0 text-xs text-muted-foreground underline underline-offset-2 hover:text-foreground"
            onClick={() => onChange({ ...selector, value: "" })}
          >
            change
          </button>
        </span>
      )}
      {kind.needs === "search" && hits.length > 0 && (
        <ul className="flex w-full flex-col divide-y divide-border rounded-md border border-border" aria-label="Matches">
          {hits.map((h) => (
            <li key={h.ref}>
              <button
                type="button"
                className="flex w-full flex-col px-3 py-2 text-left text-sm hover:bg-accent"
                onClick={() => onChange({ ...selector, value: h.ref })}
              >
                <span className="truncate">{h.title ?? h.ref.split("/").pop()}</span>
                {h.artist && <span className="truncate text-xs text-muted-foreground">{h.artist}</span>}
              </button>
            </li>
          ))}
        </ul>
      )}

      <div className="ml-auto flex items-center gap-1">
        <Button variant="ghost" size="icon-sm" aria-label="Move up" disabled={!canMoveUp} onClick={() => onMove(-1)}>
          <ArrowUp className="size-4" aria-hidden />
        </Button>
        <Button variant="ghost" size="icon-sm" aria-label="Move down" disabled={!canMoveDown} onClick={() => onMove(1)}>
          <ArrowDown className="size-4" aria-hidden />
        </Button>
        <Button variant="ghost" size="icon-sm" aria-label="Remove selector" onClick={onRemove}>
          <Trash2 className="size-4" aria-hidden />
        </Button>
      </div>
    </div>
  )
}

export type { Draft }
