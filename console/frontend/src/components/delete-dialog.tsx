import { useState } from "react"

import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
  AlertDialogTrigger,
} from "@/components/ui/alert-dialog"
import { Checkbox } from "@/components/ui/checkbox"
import { Label } from "@/components/ui/label"
import { base } from "@/lib/format"

/** The confirmation before a file is deleted. It names the file, says
 * what happens to it, and needs the checkbox and the button: a delete is
 * irreversible in spirit, and must not be one click. */
export function DeleteDialog({
  file,
  onConfirm,
  pending,
  children,
}: {
  file: string
  onConfirm: () => void
  pending: boolean
  children: React.ReactNode
}) {
  const [sure, setSure] = useState(false)
  const [open, setOpen] = useState(false)

  return (
    <AlertDialog open={open} onOpenChange={(o) => { setOpen(o); if (!o) setSure(false) }}>
      <AlertDialogTrigger asChild>{children}</AlertDialogTrigger>
      <AlertDialogContent>
        <AlertDialogHeader>
          <AlertDialogTitle>Delete {base(file)}?</AlertDialogTitle>
          <AlertDialogDescription>
            <span className="block font-mono text-xs break-all">{file}</span>
            It goes to the trash and can be restored for 30 days. If it is playing, the station moves on to
            the next track.
          </AlertDialogDescription>
        </AlertDialogHeader>
        <div className="flex items-center gap-2">
          <Checkbox id="sure" checked={sure} onCheckedChange={(v) => setSure(v === true)} />
          <Label htmlFor="sure" className="text-sm font-normal">
            I am sure
          </Label>
        </div>
        <AlertDialogFooter>
          <AlertDialogCancel>Cancel</AlertDialogCancel>
          <AlertDialogAction
            variant="destructive"
            disabled={!sure || pending}
            onClick={(e) => { e.preventDefault(); onConfirm(); setOpen(false); setSure(false) }}
          >
            Delete
          </AlertDialogAction>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  )
}
