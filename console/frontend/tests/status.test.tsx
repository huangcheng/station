import userEvent from "@testing-library/user-event"
import { screen, waitFor, within } from "@testing-library/react"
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
  {
    name: "calm",
    mount: "/calm",
    order: "shuffle",
    entries: [],
    tracks: 0,
    status: "empty",
    listeners: 0,
    now: null,
  },
]

function serve(body: unknown, status = 200, source: unknown = null) {
  vi.stubGlobal(
    "fetch",
    vi.fn(async (url: string) => {
      if (url === "/api/session") return Response.json({ authenticated: true })
      if (url === "/status-json.xsl") return Response.json({ icestats: { source } })
      return Response.json(body, { status })
    }),
  )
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

  it("counts a mount once and keeps external streams listen-only", async () => {
    serve(playing, 200, [
      { mount: "/ost", listeners: 4, title: "Duplicate" },
      { mount: "/remote", listeners: 7, title: "Remote show" },
    ])
    renderPage(<StatusPage />, [], "/console")
    await userEvent.click(await screen.findByRole("link", { name: "Status" }))
    const row = (await screen.findByText("Remote show")).closest("article")!
    expect(screen.getAllByRole("article")).toHaveLength(3)
    expect(screen.getByText("11")).toBeVisible()
    expect(screen.queryByText("Duplicate")).toBeNull()
    expect(within(row).queryByRole("button", { name: /Skip/ })).toBeNull()
    expect(within(row).getByRole("link")).toHaveAttribute("href", "/listen/remote")
    expect(screen.getByRole("link", { name: "ost" })).toHaveAttribute("href", "/playlists/ost")
  })

  it("shows public-only stations without inventing listener or playlist counts", async () => {
    serve({ message: "Playlist service offline" }, 502, { mount: "/guest", title: "Guest show" })
    renderPage(<StatusPage />, [], "/console")
    await userEvent.click(await screen.findByRole("link", { name: "Status" }))
    expect(await screen.findByText("Guest show")).toBeVisible()
    expect(screen.getByText(/Local playlists unavailable/)).toBeVisible()
    expect(screen.getByText("Listening").nextElementSibling).toHaveTextContent("—")
    expect(screen.queryByText("Create your first playlist")).toBeNull()
  })

  it("shows an error state when the station cannot be reached, not a blank", async () => {
    serve({ error: "station_unreachable", message: "the station cannot be reached" }, 502)
    renderPage(<StatusPage />, [], "/console")
    await userEvent.click(await screen.findByRole("link", { name: "Status" }))
    await waitFor(() => expect(screen.getByRole("alert")).toBeTruthy())
    expect(screen.getAllByText(/cannot be reached/i).length).toBeGreaterThan(0)
  })
})

it("filters the list without changing the live totals or skipping a broadcast", async () => {
  serve(playing)
  renderPage(<StatusPage />, [], "/console")
  await userEvent.click(await screen.findByRole("link", { name: "Status" }))
  await screen.findByText("Album A - 03")
  await userEvent.click(screen.getByRole("button", { name: "Off air" }))
  expect(screen.queryByText("Album A - 03")).toBeNull()
  expect(screen.getByText("calm")).toBeVisible()
  expect(screen.getByText("4")).toBeVisible()
  await userEvent.click(screen.getByRole("button", { name: "On air" }))
  expect(screen.getByText("Album A - 03")).toBeVisible()
  expect(screen.queryByText("calm")).toBeNull()
  expect(vi.mocked(fetch).mock.calls.some(([url]) => String(url).endsWith("/skip"))).toBe(false)
})
