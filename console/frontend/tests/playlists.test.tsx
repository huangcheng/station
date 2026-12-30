import { screen, waitFor } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { beforeEach, describe, expect, it, vi } from "vitest"

import { validate } from "../src/lib/playlists"
import { PlaylistsPage } from "../src/routes/_app/playlists.index"
import { PlaylistEditor } from "../src/routes/_app/playlists.$name"
import { renderPage } from "./render"

const one = {
  name: "ost", mount: "/ost", order: "sorted", entries: [], tracks: 2,
  status: "playing", listeners: 1, now: null,
}

beforeEach(() => vi.unstubAllGlobals())

function serve(handlers: Record<string, (init?: RequestInit) => Response>) {
  vi.stubGlobal(
    "fetch",
    vi.fn(async (url: string, init?: RequestInit) => {
      const path = new URL(url, "http://x").pathname
      const h = handlers[path]
      return h ? h(init) : new Response("[]", { status: 200 })
    }),
  )
}

describe("a playlist's rules", () => {
  it("a name is the mount: lowercase letters, digits and dashes", () => {
    expect(validate({ name: "Genshin Impact", order: "sorted", entries: [] })).toEqual([
      expect.stringMatching(/lowercase letters, digits and dashes/),
    ])
    expect(validate({ name: "ost", order: "sorted", entries: [] })).toEqual([])
  })
  it("a selector needs a value", () => {
    expect(validate({ name: "ost", order: "sorted", entries: [{ type: "genre", value: " " }] })).toEqual([
      expect.stringMatching(/a value/),
    ])
  })
})

describe("the playlists page", () => {
  it("lists what the station has", async () => {
    serve({ "/api/playlists": () => new Response(JSON.stringify([one]), { status: 200 }) })
    renderPage(<PlaylistsPage />)
    await waitFor(() => expect(screen.getByText("ost")).toBeTruthy())
  })

  it("filters playlists by current artist and track as well as mount", async () => {
    const user = userEvent.setup()
    const now = { title: "First Light", artist: "Quartet", since_ms: 5000, ref: "/lib/a.wav" }
    serve({
      "/api/playlists": () => Response.json([one, { ...one, name: "city", mount: "/city", now }]),
    })
    renderPage(<PlaylistsPage />)
    const search = await screen.findByRole("searchbox", { name: "Search playlists" })
    for (const query of ["quartet", "LIGHT", "/cit"]) {
      await user.type(search, query)
      expect(screen.getByText("city")).toBeVisible()
      expect(screen.queryByText("ost")).toBeNull()
      await user.clear(search)
      expect(screen.getByText("ost")).toBeVisible()
    }
  })

  it("shows the station's own message when a name is taken", async () => {
    serve({
      "/api/playlists": (init) =>
        (init?.method ?? "GET") === "POST"
          ? new Response(JSON.stringify({ error: "exists", message: "a playlist of that name exists" }), { status: 409 })
          : new Response("[]", { status: 200 }),
      "/api/library/genres": () => new Response('["Soundtrack"]', { status: 200 }),
      // the preview must resolve to something, or Save is rightly disabled
      "/api/playlists/preview": () =>
        new Response(JSON.stringify({ tracks: 3, sample: [] }), { status: 200 }),
    })
    renderPage(<PlaylistsPage />, [{ path: "/playlists/$name", component: PlaylistEditor }])
    const user = userEvent.setup()
    await user.click(await screen.findByRole("link", { name: /new playlist/i }))
    await user.type(screen.getByLabelText("Name"), "ost")
    await user.click(screen.getByRole("button", { name: "Add a selector" }))
    await user.click(await screen.findByRole("combobox", { name: "Genre value" }))
    await user.click(await screen.findByRole("option", { name: "Soundtrack" }))
    await user.click(screen.getByRole("button", { name: "Create" }))
    await waitFor(() => expect(screen.getByText(/a playlist of that name exists/)).toBeTruthy())
  })
})
