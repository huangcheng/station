// A point-in-time event. The public guide has no confirmed duration.
function stamp(ms: number) {
  return new Date(ms)
    .toISOString()
    .replace(/[-:]/g, "")
    .replace(/\.\d+Z$/, "Z")
}

function fold(line: string) {
  const encoder = new TextEncoder()
  let result = ""
  let bytes = 0
  for (const char of line) {
    const length = encoder.encode(char).length
    if (bytes + length > 75) {
      result += "\r\n "
      bytes = 1
    }
    result += char
    bytes += length
  }
  return result
}

export function calendarLink(name: string, label: string, at: number) {
  const channel = encodeURIComponent(name)
  const summary = label.replace(/[\r\n]+/g, " ").replace(/[\\,;]/g, "\\$&")
  const lines = [
    "BEGIN:VCALENDAR",
    "VERSION:2.0",
    "PRODID:-//Station//Radio//EN",
    "BEGIN:VEVENT",
    `UID:${channel}-${at}@${location.hostname}`,
    "DTSTAMP:" + stamp(Date.now()),
    "DTSTART:" + stamp(at * 1000),
    "SUMMARY:" + summary,
    "URL:" + location.origin + "/listen/" + channel,
    "BEGIN:VALARM",
    "TRIGGER:-PT5M",
    "ACTION:DISPLAY",
    "DESCRIPTION:" + summary,
    "END:VALARM",
    "END:VEVENT",
    "END:VCALENDAR",
    "",
  ]
  return "data:text/calendar;charset=utf-8," + encodeURIComponent(lines.map(fold).join("\r\n"))
}
