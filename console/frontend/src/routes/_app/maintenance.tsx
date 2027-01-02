import { useEffect, useState } from "react"
import { createFileRoute } from "@tanstack/react-router"

import { AlertDialog, AlertDialogAction, AlertDialogCancel, AlertDialogContent, AlertDialogDescription, AlertDialogFooter, AlertDialogHeader, AlertDialogTitle, AlertDialogTrigger } from "@/components/ui/alert-dialog"
import { Badge } from "@/components/ui/badge"
import { CheckCircle2, FileWarning, Trash2, History } from "lucide-react"
import { Button } from "@/components/ui/button"
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card"
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table"
import { ErrorFlash, Layout, Loading } from "@/components/shell"
import { useSession } from "@/session"
import { ApiError } from "@/api"
import { base, when } from "@/lib/format"
import type { AuditRow, Problem, TrashedFile } from "@/lib/types"

export const Route = createFileRoute("/_app/maintenance")({ component: MaintenancePage })

/** System › Maintenance: what could not be played, what is in the trash,
 * and what the station has changed. */
export function MaintenancePage() {
  const { get, post } = useSession()
  const [problems, setProblems] = useState<Problem[] | null>(null)
  const [trash, setTrash] = useState<TrashedFile[] | null>(null)
  const [audit, setAudit] = useState<AuditRow[] | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [pending, setPending] = useState(false)

  const load = async () => {
    try {
      const [p, t, a] = await Promise.all([
        get<Problem[]>("/api/problems"),
        get<TrashedFile[]>("/api/trash"),
        get<AuditRow[]>("/api/audit?limit=50"),
      ])
      setProblems(p)
      setTrash(t)
      setAudit(a)
      setError(null)
    } catch (e) {
      setError(e instanceof ApiError ? e.message : "The station cannot be reached.")
    }
  }
  useEffect(() => { void load() }, [])

  const restore = async (id: string) => {
    setPending(true)
    try {
      await post(`/api/trash/${id}/restore`)
      await load()
    } catch (e) {
      setError(e instanceof ApiError ? e.message : "The station cannot be reached.")
    } finally {
      setPending(false)
    }
  }

  const empty = async () => {
    setPending(true)
    try {
      await post("/api/trash/empty")
      await load()
    } catch (e) {
      setError(e instanceof ApiError ? e.message : "The station cannot be reached.")
    } finally {
      setPending(false)
    }
  }

  /** A file as a person reads it: the name, with where it lives beneath. */
  const ref = (r: string) => (
    <span className="flex flex-col">
      <span className="font-medium">{base(r)}</span>
      <span className="font-mono text-[11px] break-all text-muted-foreground">{r.slice(0, Math.max(0, r.length - base(r).length - 1)) || "/"}</span>
    </span>
  )

  return (
    <Layout title="Maintenance" group="System">
      {error && <ErrorFlash message={error} />}
      {problems === null && !error && <Loading />}

      <Card>
        <CardHeader>
          <CardTitle>
            <FileWarning /> Could not play {problems && <small className="console-state">{problems.length}</small>}
          </CardTitle>
        </CardHeader>
        <CardContent className="file-list">
          {problems && problems.length === 0 && (
            <p className="text-sm text-muted-foreground">
              <CheckCircle2 className="mr-1.5 inline size-3.5 align-[-2px] text-success" aria-hidden />
              Every file the station tried has played.
            </p>
          )}
          {problems && problems.length > 0 && (
            <Table flush className="records files">
              <TableHeader>
                <TableRow>
                  <TableHead>File</TableHead>
                  <TableHead>Reason</TableHead>
                  <TableHead className="text-right">When</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {problems.map((p) => (
                  <TableRow key={p.ref}>
                    <TableCell>{ref(p.ref)}</TableCell>
                    <TableCell data-label="Reason"><Badge variant="destructive">{p.reason}</Badge></TableCell>
                    <TableCell data-label="When" className="text-right text-muted-foreground">{when(p.at)}</TableCell>
                  </TableRow>
                ))}
              </TableBody>
            </Table>
          )}
        </CardContent>
      </Card>

      <Card>
        <CardHeader className="flex flex-row flex-wrap items-center justify-between">
          <CardTitle>
            <Trash2 /> Trash {trash && <small className="console-state">{trash.length}</small>}
          </CardTitle>
          {trash && trash.length > 0 && (
            <AlertDialog>
              <AlertDialogTrigger asChild>
                <Button variant="destructive" size="sm" disabled={pending}>Empty trash</Button>
              </AlertDialogTrigger>
              <AlertDialogContent>
                <AlertDialogHeader>
                  <AlertDialogTitle>Empty the trash?</AlertDialogTitle>
                  <AlertDialogDescription>
                    The {trash.length} file{trash.length === 1 ? "" : "s"} in it are removed for good. This cannot be undone.
                  </AlertDialogDescription>
                </AlertDialogHeader>
                <AlertDialogFooter>
                  <AlertDialogCancel>Cancel</AlertDialogCancel>
                  <AlertDialogAction variant="destructive" onClick={empty} disabled={pending}>Empty</AlertDialogAction>
                </AlertDialogFooter>
              </AlertDialogContent>
            </AlertDialog>
          )}
        </CardHeader>
        <CardContent className="file-list">
          {trash && trash.length === 0 && <p className="text-sm text-muted-foreground">The trash is empty. A deleted file stays here for 30 days.</p>}
          {trash && trash.length > 0 && (
            <Table flush className="records files">
              <TableHeader>
                <TableRow>
                  <TableHead>File</TableHead>
                  <TableHead className="text-right">Deleted</TableHead>
                  <TableHead className="w-0" />
                </TableRow>
              </TableHeader>
              <TableBody>
                {trash.map((t) => (
                  <TableRow key={t.id}>
                    <TableCell>{ref(t.ref)}</TableCell>
                    <TableCell data-label="Deleted" className="text-right text-muted-foreground">{when(t.at)}</TableCell>
                    <TableCell className="w-0">
                      <Button variant="outline" size="sm" disabled={pending} onClick={() => void restore(t.id)}>Restore</Button>
                    </TableCell>
                  </TableRow>
                ))}
              </TableBody>
            </Table>
          )}
        </CardContent>
      </Card>

      <Card>
        <CardHeader>
          <CardTitle><History /> Recent changes</CardTitle>
        </CardHeader>
        <CardContent className="file-list">
          {audit && audit.length === 0 && <p className="text-sm text-muted-foreground">No changes recorded.</p>}
          {audit && audit.length > 0 && (
            <Table flush className="records files">
              <TableHeader>
                <TableRow>
                  <TableHead className="text-right">When</TableHead>
                  <TableHead>Action</TableHead>
                  <TableHead>Target</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {audit.map((a, i) => (
                  <TableRow key={i}>
                    <TableCell data-label="When" className="text-right text-muted-foreground">{when(a.at)}</TableCell>
                    <TableCell data-label="Action"><Badge variant="secondary">{base(a.action)}</Badge></TableCell>
                    <TableCell data-label="Target">{ref(a.target)}</TableCell>
                  </TableRow>
                ))}
              </TableBody>
            </Table>
          )}
        </CardContent>
      </Card>
    </Layout>
  )
}
