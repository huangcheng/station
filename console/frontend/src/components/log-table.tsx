import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table"
import type { LogLine } from "@/lib/types"

const TEXT_TONE: Record<string, string> = {
  ERROR: "text-destructive",
  WARN: "text-warning",
}

export function LogTable({ lines }: { lines: LogLine[] }) {
  return (
    <Table flush className="records messages">
      <TableHeader>
        <TableRow>
          <TableHead className="w-0">Time</TableHead>
          <TableHead className="w-0">Level</TableHead>
          <TableHead className="w-full">Message</TableHead>
        </TableRow>
      </TableHeader>
      <TableBody>
        {lines.map((l, i) => (
          <TableRow key={i}>
            <TableCell className="whitespace-nowrap font-mono text-xs text-muted-foreground">
              {l.at.replace(/^\[|\]$/g, "")}
            </TableCell>
            <TableCell>
              <span className={`font-mono text-xs font-semibold ${TEXT_TONE[l.level] ?? "text-muted-foreground"}`}>{l.level || "—"}</span>
            </TableCell>
            <TableCell className={`font-mono text-[13px] wrap-anywhere whitespace-pre-wrap ${TEXT_TONE[l.level] ?? ""}`}>
              {l.text.replace(/^\[[^\]]*\]\s*\S+\s*/, "")}
            </TableCell>
          </TableRow>
        ))}
      </TableBody>
    </Table>
  )
}
