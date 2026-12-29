import { expect, it } from "vitest"
import { monitorHealth } from "../src/studio/monitor-health"

it("distinguishes silence from stalled playback and unavailable meters", () => {
  const check = monitorHealth()
  for (let i = 0; i < 15; i++) expect(check(i, null)).toBeNull()
  for (let i = 15; i < 24; i++) expect(check(i, 0)).toBeNull()
  expect(check(24, 0)).toMatch(/below/)
  expect(check(25, 0.2)).toBeNull()
  for (let i = 0; i < 9; i++) expect(check(25, 0)).toBeNull()
  expect(check(25, 0)).toMatch(/stalled/)
  expect(check(26, 0.2)).toBeNull()
})
