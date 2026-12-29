import userEvent from "@testing-library/user-event"
import { screen, waitFor } from "@testing-library/react"
import { describe, expect, it, vi } from "vitest"
import { StatusPage } from "../src/routes/_app/console"
import { renderPage } from "./render"

const playing = [
  {
    name: "ost",
    mount: "/ost",
    order: "sorted",
    entries: [],
    tracks: 2,
    status: "playing",
    listeners: 4,
    now: { ref: "/lib/a.flac", title: "Album A - 03", artist: "Orchestra", since_ms: 12000 },
  },
  { name: "calm", mount: "/calm", order: "shuffle", entries: [], tracks: 0, status: "empty", listeners: 0, now: null },
]

function serve(body: unknown, status = 200) {
  vi.stubGlobal("fetch", vi.fn(async () => new Response(JSON.stringify(body), { status })))
}

describe("the status page", () => {
  it("shows every playlist with what is on air", async () => {
    serve(playing)
    renderPage(<StatusPage />, [], "/console")
    await userEvent.click(await screen.findByRole("link", { name: "Status" }))
    await waitFor(() => expect(screen.getByText("ost")).toBeTruthy())
    expect(screen.getByText("Album A - 03")).toBeTruthy()
    // the listeners, in the table and in the strip above it
    expect(screen.getAllByText("4").length).toBeGreaterThan(0)
    expect(screen.getAllByText(/nothing to play/i).length).toBeGreaterThan(0)
  })

  it("shows an error state when the station cannot be reached, not a blank", async () => {
    serve({ error: "station_unreachable", message: "the station cannot be reached" }, 502)
    renderPage(<StatusPage />, [], "/console")
    await userEvent.click(await screen.findByRole("link", { name: "Status" }))
    await waitFor(() => expect(screen.getByRole("alert")).toBeTruthy())
    expect(screen.getAllByText(/cannot be reached/i).length).toBeGreaterThan(0)
  })
})
