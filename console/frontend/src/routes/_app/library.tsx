import { useStationQuery } from "@/hooks/use-station-query"
import { useEffect, useMemo, useState } from "react"
import { createFileRoute } from "@tanstack/react-router"
import { FolderPlus, Trash2, X, FolderOpen, FileAudio, Copy } from "lucide-react"

import { Button } from "@/components/ui/button"
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card"
import { Input } from "@/components/ui/input"
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table"
import { DeleteDialog } from "@/components/delete-dialog"
import { ErrorFlash, Layout, Loading } from "@/components/shell"
import { useSession } from "@/session"
import { ApiError } from "@/api"
import { base } from "@/lib/format"
import type { Track } from "@/lib/types"

export const Route = createFileRoute("/_app/library")({ component: LibraryPage })

/** Configure › Library: the folders the station scans, and the tracks in them. */
export function LibraryPage() {
  const { get, put, del, device } = useSession()
  type Folders = { roots: string[]; revision?: string; allowed?: string[] }
  const [catalog, setCatalog] = useState<Folders>()
  const allowed = catalog?.allowed ?? []
  const [roots, setRoots] = useState<string[] | null>(null)
  const [tracks, setTracks] = useState<Track[] | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [rootError, setRootError] = useState<string | null>(null)
  const [newRoot, setNewRoot] = useState("")
  const [q, setQ] = useState("")
  const [pending, setPending] = useState(false)

  const load = async () => {
    try {
      const [r, t] = await Promise.all([
        get<Folders>("/api/library/roots"),
        get<Track[]>("/api/library/tracks"),
      ])
      setCatalog(r)
      setRoots(r.roots)
      setTracks(t)
      setError(null)
    } catch (e) {
      setError(e instanceof ApiError ? e.message : "The station cannot be reached.")
    }
  }
  useEffect(() => {
    void load()
  }, [])

  const setRootsOn = async (next: string[]) => {
    setPending(true)
    setRootError(null)
    try {
      const r = await put<Folders>("/api/library/roots", device ? { roots: next, revision: catalog?.revision } : { roots: next })
      setNewRoot("")
      setCatalog(r)
      setRoots(r.roots)
      // the index follows the files on the next scan
      setTimeout(() => void load(), 1500)
    } catch (e) {
      setRootError(e instanceof ApiError ? e.message : "The station cannot be reached.")
    } finally {
      setPending(false)
    }
  }

  const removeTrack = async (ref: string) => {
    setPending(true)
    try {
      await del("/api/library/tracks", { ref })
      // the index follows the file on the next scan; drop the row now
      setTracks((ts) => (ts ?? []).filter((t) => t.ref !== ref))
      setTimeout(() => void load(), 1500)
    } catch (e) {
      setError(e instanceof ApiError ? e.message : "The station cannot be reached.")
    } finally {
      setPending(false)
    }
  }

  const [duplicates, setDuplicates] = useState(false)
  const candidates = useMemo(() => {
    const groups = new Map<string, string[]>()
    for (const t of tracks ?? []) {
      if (!t.title?.trim() || !t.artist?.trim()) continue
      const key = JSON.stringify([t.title.trim(), t.artist.trim()]).normalize("NFC").toLowerCase()
      const refs = groups.get(key) ?? []
      refs.push(t.ref)
      groups.set(key, refs)
    }
    return new Set([...groups.values()].filter((refs) => refs.length > 1).flat())
  }, [tracks])
  const shown = (tracks ?? []).filter((t) => {
    if (duplicates && !candidates.has(t.ref)) return false
    if (!q.trim()) return true
    const h = `${t.title ?? ""} ${t.artist ?? ""} ${t.album ?? ""} ${base(t.ref)}`.toLowerCase()
    return h.includes(q.trim().toLowerCase())
  })

  return (
    <Layout title="Library">
      {error && <ErrorFlash message={error} />}

      <div className="library-sources">
      <Card>
        <CardHeader>
          <CardTitle><FolderOpen /> Folders</CardTitle>
        </CardHeader>
        <CardContent className="flex flex-col gap-3">
          {roots === null && !error && <Loading />}
          {roots && roots.length === 0 && (
            <p className="text-sm text-muted-foreground">No folders mounted.</p>
          )}
          {roots && roots.length > 0 && (
            <ul className="flex flex-col gap-2">
              {roots.map((r) => (
                <li key={r} className="flex items-center justify-between gap-2">
                  <code className="min-w-0 break-all rounded-md bg-muted px-2 py-1 font-mono text-xs">
                    {r}
                  </code>
                  <Button
                    variant="ghost"
                    size="sm"
                    aria-label={`Unmount ${r}`}
                    disabled={pending || (!!device && roots.some((path) => !allowed.includes(path)))}
                    onClick={() => {
                      if (!device || window.confirm("Unmount " + r + "? Playlists may lose tracks. Files stay on the device."))
                        void setRootsOn(roots.filter((x) => x !== r))
                    }}
                  >
                    <X className="size-4" aria-hidden /> Unmount
                  </Button>
                </li>
              ))}
            </ul>
          )}
          <form
            className="flex items-center gap-2"
            onSubmit={(e) => {
              e.preventDefault()
              if (roots && newRoot.trim() && !roots.includes(newRoot.trim()))
                void setRootsOn([...roots, newRoot.trim()])
            }}
          >
            {device ? (
              <select aria-label="Folder to mount" className="min-w-0 flex-1 rounded-md border bg-background p-2 text-sm"
                value={newRoot} disabled={pending || !allowed.length}
                onChange={(e) => setNewRoot(e.target.value)}>
                <option value="">{allowed.length ? "Choose an approved folder" : "No folders approved on device"}</option>
                {allowed.map((path) => <option key={path} value={path} disabled={roots?.includes(path)}>{path}</option>)}
              </select>
            ) : <Input
              className="flex-1 font-mono text-xs"
              aria-label="Folder to mount"
              placeholder="/srv/music/album"
              value={newRoot}
              onChange={(e) => setNewRoot(e.target.value)}
            />}
            <Button
              type="submit"
              variant="outline"
              disabled={pending || !roots || !newRoot.trim() || roots.includes(newRoot.trim())}
            >
              <FolderPlus className="size-4" aria-hidden /> Mount
            </Button>
          </form>
          {rootError && (
            <p role="alert" className="text-sm text-destructive">
              {rootError}
            </p>
          )}
        </CardContent>
      </Card>
      {!device && <AudioImport />}
      </div>
      <div className="console-toolbar">
        <Button
          variant={duplicates ? "default" : "outline"}
          aria-pressed={duplicates}
          onClick={() => setDuplicates(!duplicates)}
        >
          <Copy /> Matching title &amp; artist ({candidates.size})
        </Button>
        <Input
          className="order-first w-full sm:max-w-sm"
          type="search"
          aria-label="Search tracks"
          placeholder="Search by title, artist, album"
          value={q}
          onChange={(e) => setQ(e.target.value)}
        />
        <span className="shrink-0 text-xs tabular-nums text-muted-foreground">
          {tracks && `${shown.length} of ${tracks.length} tracks`}
        </span>
      </div>

      {!error && tracks === null && <Loading />}
      {tracks && tracks.length === 0 && (
        <p className="text-sm text-muted-foreground">The library is empty: mount a folder above.</p>
      )}
      {tracks && tracks.length > 0 && !shown.length && (
        <div role="status" className="rounded-xl border bg-card p-6 text-sm">
          No matching tracks.{" "}
          <Button
            variant="outline"
            size="sm"
            onClick={() => {
              setQ("")
              setDuplicates(false)
            }}
          >
            Clear search
          </Button>
        </div>
      )}
      {shown.length > 0 && (
        <Table flush className="records tracks">
          <TableHeader>
            <TableRow>
              <TableHead>Title</TableHead>
              <TableHead>Artist</TableHead>
              <TableHead>Album</TableHead>
              <TableHead>Genre</TableHead>
              <TableHead className="w-0" />
            </TableRow>
          </TableHeader>
          <TableBody>
            {shown.map((t) => (
              <TableRow key={t.ref}>
                <TableCell className="font-medium" title={t.ref}>
                  {t.title ?? base(t.ref)}
                  {duplicates && <code className="block text-xs wrap-anywhere whitespace-normal text-muted-foreground">{t.ref}</code>}
                </TableCell>
                <TableCell data-label="Artist">{t.artist ?? "—"}</TableCell>
                <TableCell data-label="Album">{t.album ?? "—"}</TableCell>
                <TableCell data-label="Genre">{t.genre ?? "—"}</TableCell>
                <TableCell className="w-0">
                  {!device && <DeleteDialog file={t.ref} pending={pending} onConfirm={() => void removeTrack(t.ref)}>
                    <Button variant="ghost" size="sm" aria-label={`Delete ${base(t.ref)}`}>
                      <Trash2 className="size-4" aria-hidden /> Delete
                    </Button>
                  </DeleteDialog>}
                </TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      )}
    </Layout>
  )
}

function AudioImport() {
  const { data, error, refresh } = useStationQuery<{ enabled: boolean; available: number; limit: number }>(
    "/api/imports",
  )
  const [status, setStatus] = useState("")
  const [pending, setPending] = useState(false)
  if (error) return <ErrorFlash message={error} />
  if (!data?.enabled) return null
  async function upload(file: File) {
    if (!data || file.size > data.limit) {
      setStatus("Select a WAV file up to 128 MiB.")
      return
    }
    setPending(true)
    try {
      const result = await fetch("/api/imports", {
        method: "POST",
        headers: { "Content-Type": "audio/wav" },
        body: file,
      })
      setStatus(
        result.ok
          ? "Imported. The next library scan will pick up the file."
          : (await result.json()).detail || "Upload failed",
      )
      await refresh()
    } catch {
      setStatus("Upload interrupted. Check the library before retrying.")
    } finally {
      setPending(false)
    }
  }
  return (
    <Card>
      <CardHeader>
        <CardTitle><FileAudio /> Import audio</CardTitle>
      </CardHeader>
      <CardContent className="space-y-3 text-sm text-muted-foreground">
        <p>PCM WAV · 128 MiB maximum · {(data.available / 1073741824).toFixed(1)} GiB free</p>
        <Input
          aria-label="Import WAV"
          type="file"
          accept=".wav"
          disabled={pending}
          onChange={(e) => {
            const file = e.target.files?.[0]
            if (file) void upload(file)
            e.target.value = ""
          }}
        />
        <p role="status">{pending ? "Uploading…" : status}</p>
      </CardContent>
    </Card>
  )
}
