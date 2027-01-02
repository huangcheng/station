import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table"
import type { LogLine } from "@/lib/types"

const LEVEL_TONE: Record<string, { badge: string; text: string }> = {
  ERROR: { badge: "bad", text: "text-destructive" },
  WARN: { badge: "wait", text: "text-warning" },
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
              <span className="console-state" data-tone={LEVEL_TONE[l.level]?.badge}>
                {l.level || "—"}
              </span>
            </TableCell>
            <TableCell
              className={`font-mono text-[13px] wrap-anywhere whitespace-pre-wrap ${LEVEL_TONE[l.level]?.text ?? ""}`}
            >
              {l.text.replace(/^\[[^\]]*\]\s*\S+\s*/, "")}
            </TableCell>
          </TableRow>
        ))}
      </TableBody>
    </Table>
  )
}
