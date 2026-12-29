import { useEffect, useState } from "react"
import { createFileRoute, useNavigate, useParams } from "@tanstack/react-router"

import { AlertDialog, AlertDialogAction, AlertDialogCancel, AlertDialogContent, AlertDialogDescription, AlertDialogFooter, AlertDialogHeader, AlertDialogTitle, AlertDialogTrigger } from "@/components/ui/alert-dialog"
import { Button } from "@/components/ui/button"
import { Input } from "@/components/ui/input"
import { Label } from "@/components/ui/label"
import { ErrorFlash, Layout, Loading } from "@/components/shell"
import { SelectorPicker } from "@/components/selector-picker"
import { PreviewPanel, usePreview } from "@/components/playlist-preview"
import { useSession } from "@/session"
import { ApiError } from "@/api"
import { validate, type Draft } from "@/lib/playlists"
import type { Playlist } from "@/lib/types"

export const Route = createFileRoute("/_app/playlists/$name")({ component: PlaylistEditor })

const empty: Draft = { name: "", order: "sorted", entries: [{ type: "genre", value: "" }] }

/** The editor, for a new playlist (`$name` is "new") or an existing one. */
export function PlaylistEditor() {
  const { name } = useParams({ from: "/_app/playlists/$name" })
  const isNew = name === "new"
  const { get, post, put, del } = useSession()
  const nav = useNavigate()
  const [draft, setDraft] = useState<Draft | null>(null)
  const [existing, setExisting] = useState<Playlist | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [rules, setRules] = useState<string[]>([])
  const [busy, setBusy] = useState(false)
  const { preview, busy: resolving } = usePreview(draft)

  useEffect(() => {
    if (isNew) return setDraft({ ...empty, entries: [] })
    void get<Playlist>(`/api/playlists/${name}`).then(
      (p) => {
        setExisting(p)
        setDraft({ name: p.name, order: p.order, entries: p.entries })
      },
      (e) => setError(e instanceof ApiError ? e.message : "The station cannot be reached."),
    )
  }, [isNew, name, get])

  // Only a resolved empty answer blocks Save: a preview that is still in
  // flight, or that could not be resolved, is advisory, not a veto. No
  // selectors at all is the same answer: the station resolves it to nothing.
  const nothingToPlay =
    draft !== null &&
    (draft.entries.length === 0 || (!resolving && preview !== null && preview.tracks === 0))

  const save = async () => {
    if (!draft) return
    const problems = validate(draft)
    setRules(problems)
    if (problems.length) return
    setBusy(true)
    try {
      const body = { name: draft.name, order: draft.order, entries: draft.entries }
      if (isNew) await post("/api/playlists", body)
      else await put(`/api/playlists/${draft.name}`, body)
      void nav({ to: "/playlists" })
    } catch (e) {
      setError(e instanceof ApiError ? e.message : "The station cannot be reached.")
    } finally {
      setBusy(false)
    }
  }

  const remove = async () => {
    setBusy(true)
    try {
      await del(`/api/playlists/${name}`)
      void nav({ to: "/playlists" })
    } catch (e) {
      setError(e instanceof ApiError ? e.message : "The station cannot be reached.")
    } finally {
      setBusy(false)
    }
  }

  return (
    <Layout
      title={isNew ? "New playlist" : name}
      group="Configure"
      description={isNew ? "Name the playlist, choose a playback order and preview your selection." : "Change what plays, or in what order."}
      actions={
        existing && (
          <AlertDialog>
            <AlertDialogTrigger asChild>
              <Button variant="destructive" disabled={busy}>Delete</Button>
            </AlertDialogTrigger>
            <AlertDialogContent>
              <AlertDialogHeader>
                <AlertDialogTitle>Delete {name}?</AlertDialogTitle>
                <AlertDialogDescription>
                  Its mount goes away and its listeners are disconnected. This cannot be undone.
                </AlertDialogDescription>
              </AlertDialogHeader>
              <AlertDialogFooter>
                <AlertDialogCancel>Cancel</AlertDialogCancel>
                <AlertDialogAction onClick={remove} disabled={busy}>Delete</AlertDialogAction>
              </AlertDialogFooter>
            </AlertDialogContent>
          </AlertDialog>
        )
      }
    >
      {error && <ErrorFlash message={error} />}
      {!draft && !error && <Loading />}
      {draft && (
        <form
          className="grid min-w-0 flex-1 grid-cols-1 gap-6 rounded-xl border bg-card p-4 sm:p-6 lg:grid-cols-[minmax(0,1fr)_320px] lg:items-start"
          onSubmit={(e) => {
            e.preventDefault()
            void save()
          }}
        >
          <div className="flex flex-col gap-2">
            <Label htmlFor="name">Name</Label>
            <Input
              id="name"
              className="font-mono"
              value={draft.name}
              disabled={!isNew}
              onChange={(e) => setDraft({ ...draft, name: e.target.value })}
              aria-describedby="name-hint"
            />
            <p id="name-hint" className="text-xs text-muted-foreground">
              The name is the mount: lowercase letters, digits and dashes, 1 to 32 of them.
            </p>
          </div>

          <fieldset className="flex flex-col gap-2">
            <legend className="text-sm leading-none font-medium">Order</legend>
            <div className="flex flex-col gap-2">
              {([
                { value: "sorted", label: "Albums in order" },
                { value: "shuffle", label: "Whole albums shuffled" },
              ] as const).map((o) => (
                <label
                  key={o.value}
                  className={`flex cursor-pointer items-center gap-2.5 rounded-md border px-3 py-2 text-sm ${
                    draft.order === o.value ? "border-primary bg-primary/10" : "border-border bg-card"
                  }`}
                >
                  <input
                    type="radio"
                    name="order"
                    value={o.value}
                    checked={draft.order === o.value}
                    onChange={() => setDraft({ ...draft, order: o.value })}
                    className="accent-[var(--primary)]"
                  />
                  {o.label}
                </label>
              ))}
            </div>
          </fieldset>

          <fieldset className="flex flex-col gap-3 lg:col-start-1">
            <div className="flex items-center justify-between">
              <legend className="text-sm leading-none font-medium">Selectors</legend>
              <Button type="button" variant="outline" size="sm" onClick={() => setDraft({ ...draft, entries: [...draft.entries, { type: "genre", value: "" }] })}>
                Add a selector
              </Button>
            </div>
            {draft.entries.length === 0 && (
              <p className="text-sm text-muted-foreground">No selectors: the playlist has nothing to play.</p>
            )}
            {draft.entries.map((s, i) => (
              <div key={i} className="flex items-start gap-3">
                <span
                  aria-hidden
                  className="mt-3.5 grid size-6 shrink-0 place-items-center rounded-full bg-muted text-xs font-medium tabular-nums text-muted-foreground"
                >
                  {i + 1}
                </span>
                <div className="min-w-0 flex-1">
                  <SelectorPicker
                key={i}
                selector={s}
                onChange={(next) => setDraft({ ...draft, entries: draft.entries.map((e, j) => (j === i ? next : e)) })}
                onRemove={() => setDraft({ ...draft, entries: draft.entries.filter((_, j) => j !== i) })}
                onMove={(dir) => {
                  const j = i + dir
                  if (j < 0 || j >= draft.entries.length) return
                  const next = [...draft.entries]
                  ;[next[i], next[j]] = [next[j], next[i]]
                  setDraft({ ...draft, entries: next })
                }}
                  canMoveUp={i > 0}
                  canMoveDown={i < draft.entries.length - 1}
                />
                </div>
              </div>
            ))}
          </fieldset>

          <div className="lg:col-start-2 lg:row-start-1 lg:row-span-4">
            <PreviewPanel preview={preview} busy={resolving} />
          </div>

          {rules.length > 0 && (
            <ul role="alert" className="flex flex-col gap-1 text-sm text-destructive lg:col-start-1">
              {rules.map((r) => (
                <li key={r}>{r}</li>
              ))}
            </ul>
          )}

          <div className="flex flex-wrap items-center gap-3 lg:col-start-1">
            <Button type="submit" disabled={busy || nothingToPlay}>
              {isNew ? "Create" : "Save"}
            </Button>
            {nothingToPlay && <span className="text-xs text-warning">Nothing to play</span>}
            {resolving && preview === null && <span className="text-xs text-muted-foreground">Resolving…</span>}
            <Button type="button" variant="ghost" onClick={() => nav({ to: "/playlists" })}>
              Cancel
            </Button>
          </div>
        </form>
      )}
    </Layout>
  )
}
