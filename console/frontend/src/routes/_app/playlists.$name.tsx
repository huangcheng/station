import { useEffect, useState } from "react"
import { createFileRoute, useNavigate, useParams } from "@tanstack/react-router"

import { AlertDialog, AlertDialogAction, AlertDialogCancel, AlertDialogContent, AlertDialogDescription, AlertDialogFooter, AlertDialogHeader, AlertDialogTitle, AlertDialogTrigger } from "@/components/ui/alert-dialog"
import { Button } from "@/components/ui/button"
import { Input } from "@/components/ui/input"
import { Label } from "@/components/ui/label"
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select"
import { ErrorFlash, Layout, Loading } from "@/components/shell"
import { SelectorPicker } from "@/components/selector-picker"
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
      description={isNew ? "A name, an order, and the selectors that pick its tracks." : "Change what plays, or in what order."}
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
          className="flex max-w-3xl flex-col gap-6"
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

          <div className="flex flex-col gap-2">
            <Label htmlFor="order">Order</Label>
            <Select value={draft.order} onValueChange={(o) => setDraft({ ...draft, order: o as Draft["order"] })}>
              <SelectTrigger id="order" className="w-64">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="sorted">sorted: albums in order</SelectItem>
                <SelectItem value="shuffle">shuffle: whole albums shuffled</SelectItem>
              </SelectContent>
            </Select>
          </div>

          <div className="flex flex-col gap-3">
            <div className="flex items-center justify-between">
              <Label>Selectors</Label>
              <Button type="button" variant="outline" size="sm" onClick={() => setDraft({ ...draft, entries: [...draft.entries, { type: "genre", value: "" }] })}>
                Add a selector
              </Button>
            </div>
            {draft.entries.length === 0 && (
              <p className="text-sm text-muted-foreground">No selectors: the playlist has nothing to play.</p>
            )}
            {draft.entries.map((s, i) => (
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
            ))}
          </div>

          {rules.length > 0 && (
            <ul role="alert" className="flex flex-col gap-1 text-sm text-destructive">
              {rules.map((r) => (
                <li key={r}>{r}</li>
              ))}
            </ul>
          )}

          <div className="flex gap-3">
            <Button type="submit" disabled={busy}>
              {isNew ? "Create" : "Save"}
            </Button>
            <Button type="button" variant="ghost" onClick={() => nav({ to: "/playlists" })}>
              Cancel
            </Button>
          </div>
        </form>
      )}
    </Layout>
  )
}
