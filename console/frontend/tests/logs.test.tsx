import { screen, waitFor } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { beforeEach, describe, expect, it, vi } from "vitest"

import { LogsPage } from "../src/routes/_app/logs"
import { renderPage } from "./render"

const rows = [
  { text: "[2026-12-24  10:00:01] WARN cannot play 02.flac", level: "WARN", at: "[2026-12-24  10:00:01]" },
  { text: "[2026-12-24  10:00:00] INFO bound 127.0.0.1:8000", level: "INFO", at: "[2026-12-24  10:00:00]" },
]

beforeEach(() => vi.unstubAllGlobals())

describe("the logs page", () => {
  it("loads recent console actions only when the operator opens the history", async () => {
    const history = [{ id: 1, at: 1700000000, actor: "host", operation: "PUT /api/schedule", status: 200 }]
    const fetcher = vi.fn(async (url: string) => Response.json(url === "/api/changes" ? history : rows))
    vi.stubGlobal("fetch", fetcher)
    renderPage(<LogsPage />)
    await screen.findByText("WARN")
    expect(fetcher.mock.calls.some(([url]) => url === "/api/changes")).toBe(false)
    await userEvent.setup().click(screen.getByText("Recent console actions"))
    expect(await screen.findByText("PUT /api/schedule · 200")).toBeVisible()
    expect(screen.getByText(/· host/)).toBeVisible()
  })

  it("shows the newest line first, the level as a word", async () => {
    vi.stubGlobal("fetch", vi.fn(async () => new Response(JSON.stringify(rows), { status: 200 })))
    renderPage(<LogsPage />)
    await waitFor(() => expect(screen.getByText(/cannot play 02\.flac/)).toBeTruthy())
    expect(screen.getByText("WARN")).toBeTruthy()
    expect(screen.getByText("INFO")).toBeTruthy()
  })

  it("asks the station for the level chosen", async () => {
    const f = vi.fn(async (url: string) => {
      const level = new URL(url, "http://x").searchParams.get("level")
      return new Response(JSON.stringify(level === "WARN" ? rows.slice(0, 1) : rows), { status: 200 })
    })
    vi.stubGlobal("fetch", f)
    renderPage(<LogsPage />)
    const user = userEvent.setup()
    await waitFor(() => expect(screen.getByText("INFO")).toBeTruthy())
    await user.click(screen.getByRole("combobox", { name: "Level" }))
    await user.click(await screen.findByRole("option", { name: "WARN" }))
    await waitFor(() => expect(screen.queryByText("INFO")).toBeNull())
  })
})
