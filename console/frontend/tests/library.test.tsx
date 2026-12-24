import { screen, waitFor } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { beforeEach, describe, expect, it, vi } from "vitest"

import { LibraryPage } from "../src/routes/_app/library"
import { renderPage } from "./render"

const tracks = [
  { ref: "/lib/ost/01.flac", title: "01", artist: "Orchestra", album: "OST", genre: "Soundtrack", track_no: 1 },
  { ref: "/lib/ost/02.flac", title: "02", artist: "Orchestra", album: "OST", genre: "Soundtrack", track_no: 2 },
]

beforeEach(() => vi.unstubAllGlobals())

function serve() {
  const f = vi.fn(async (url: string, init?: RequestInit) => {
    const p = new URL(url, "http://x").pathname
    if (p === "/api/library/tracks") return new Response(JSON.stringify(tracks), { status: 200 })
    if (p === "/api/library/roots") return new Response(JSON.stringify({ roots: ["/lib/ost"] }), { status: 200 })
    if (p === "/api/library/tracks" && (init?.method ?? "") === "DELETE")
      return new Response(JSON.stringify({ id: "abc", path: "/t/abc" }), { status: 200 })
    if ((init?.method ?? "") === "DELETE") return new Response(JSON.stringify({ id: "abc", path: "/t/abc" }), { status: 200 })
    return new Response("[]", { status: 200 })
  })
  vi.stubGlobal("fetch", f)
  return f
}

describe("the library page", () => {
  it("lists the tracks and the roots", async () => {
    serve()
    renderPage(<LibraryPage />)
    await waitFor(() => expect(screen.getByText("01")).toBeTruthy())
    expect(screen.getAllByText("Orchestra").length).toBeGreaterThan(0)
    expect(screen.getByText("/lib/ost")).toBeTruthy()
  })

  it("sends nothing until the delete is confirmed twice", async () => {
    const f = serve()
    renderPage(<LibraryPage />)
    const user = userEvent.setup()
    await waitFor(() => expect(screen.getByText("01")).toBeTruthy())
    await user.click(screen.getAllByRole("button", { name: /delete/i })[0])
    expect(screen.getByText("Delete 01.flac?")).toBeTruthy()
    const deletes = () => f.mock.calls.filter((c) => (c[1]?.method ?? "") === "DELETE").length
    expect(deletes()).toBe(0)
    const confirm = screen.getByRole("button", { name: /^delete$/i })
    expect(confirm).toBeDisabled()
    await user.click(screen.getByLabelText(/i am sure/i))
    await user.click(confirm)
    await waitFor(() => expect(deletes()).toBe(1))
  })
})
