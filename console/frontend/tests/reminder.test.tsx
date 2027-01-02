import { expect, it } from "vitest"
import { calendarLink } from "../src/radio/reminder"

it("keeps the public channel link, UTC time and reminder safe for a calendar import", () => {
  const label = "Morning, radio; " + "音".repeat(60) + "\nLOCATION:extra"
  const data = decodeURIComponent(calendarLink("~city", label, 1800000000).split(",")[1])
  expect(data).toContain("DTSTART:20270115T080000Z\r\n")
  expect(data).toContain("TRIGGER:-PT5M")
  expect(data).toContain("URL:" + location.origin + "/listen/~city")
  expect(data).not.toContain("\nLOCATION:")
  expect(data.replace(/\r\n /g, "")).toContain("Morning\\, radio\\; ")
  for (const line of data.split("\r\n")) expect(new TextEncoder().encode(line).length).toBeLessThanOrEqual(75)
})
