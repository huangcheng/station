import { Badge } from "@/components/ui/badge"
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table"
import type { LogLine } from "@/lib/types"

const TONE: Record<string, "default" | "secondary" | "destructive" | "outline"> = {
  ERROR: "destructive",
  WARN: "outline",
  INFO: "secondary",
  DEBUG: "outline",
}

/** The station's log, newest first, in mono. The level is a word, and a
 * colour: never the colour alone. */
export function LogTable({ lines }: { lines: LogLine[] }) {
  return (
    <Table flush>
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
            <TableCell className="whitespace-nowrap font-mono text-xs text-muted-foreground">{l.at}</TableCell>
            <TableCell>
              <Badge variant={TONE[l.level] ?? "secondary"}>{l.level || "—"}</Badge>
            </TableCell>
            <TableCell className="font-mono text-xs break-all">
              {l.text.replace(/^\[[^\]]*\]\s*\S+\s*/, "")}
            </TableCell>
          </TableRow>
        ))}
      </TableBody>
    </Table>
  )
}
