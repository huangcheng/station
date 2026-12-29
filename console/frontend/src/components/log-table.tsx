import { Badge } from "@/components/ui/badge"
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table"
import type { LogLine } from "@/lib/types"

const TONE: Record<string, "default" | "secondary" | "destructive" | "outline"> = {
  ERROR: "destructive",
  WARN: "outline",
  INFO: "secondary",
  DEBUG: "outline",
}

const TEXT_TONE: Record<string, string> = {
  ERROR: "text-destructive",
  WARN: "text-warning",
}

/** The station's log, newest first, in mono. The level is a word, and a
 * colour: never the colour alone. The message carries the tone too, so a
 * fault is findable while scrolling rather than only at its badge. */
export function LogTable({ lines }: { lines: LogLine[] }) {
  return (
    <Table flush className="records messages">
      <TableHeader>
        <TableRow>
          <TableHead className="w-0">Time</TableHead>
          <TableHead className="w-0">Level</TableHead>
          <TableHead className="w-full">Text</TableHead>
        </TableRow>
      </TableHeader>
      <TableBody>
        {lines.map((l, i) => (
          <TableRow key={i}>
            <TableCell className="whitespace-nowrap font-mono text-xs text-muted-foreground">
              {l.at.replace(/^\[|\]$/g, "")}
            </TableCell>
            <TableCell>
              <Badge variant={TONE[l.level] ?? "secondary"}>{l.level || "—"}</Badge>
            </TableCell>
            <TableCell className={`font-mono text-[13px] break-all ${TEXT_TONE[l.level] ?? ""}`}>
              {l.text.replace(/^\[[^\]]*\]\s*\S+\s*/, "")}
            </TableCell>
          </TableRow>
        ))}
      </TableBody>
    </Table>
  )
}
