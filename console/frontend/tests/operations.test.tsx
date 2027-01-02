import { afterEach, expect, it, vi } from "vitest"
import { render, screen } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { createMemoryHistory, createRouter, RouterProvider } from "@tanstack/react-router"
import { routeTree } from "../src/routeTree.gen"

afterEach(() => {
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

function visit(path: string, role: string) {
  const fetcher = vi.fn(async (path: string, init?: RequestInit) => {
    if (path === "/api/session") return Response.json({ authenticated: true, role })
    if (path === "/api/dj") return Response.json([{ mount: "/city", status: "playing", title: "Morning" }])
    if (path === "/api/schedule")
      return Response.json({ available: true, schedule: null, status: "Disabled" })
    if (path === "/api/changes") return Response.json([])
    if (path === "/api/playlists/city/skip" && init?.method === "POST")
      return new Response(null, { status: 204 })
    throw new Error(path)
  })
  vi.stubGlobal("fetch", fetcher)
  const router = createRouter({ routeTree, history: createMemoryHistory({ initialEntries: [path] }) })
  render(<RouterProvider router={router} />)
  return fetcher
}

it("redirects a DJ away from administration and confirms each broadcast change", async () => {
  const fetcher = visit("/library", "dj")
  const user = userEvent.setup()
  const button = await screen.findByRole("button", { name: "Skip for everyone" })
  expect(fetcher.mock.calls.map(([p]) => p)).not.toContain("/api/library/tracks")
  const confirm = vi.spyOn(window, "confirm").mockReturnValueOnce(false).mockReturnValueOnce(true)
  await user.click(button)
  expect(fetcher.mock.calls.some(([, i]) => i?.method === "POST")).toBe(false)
  await user.click(button)
  expect(confirm).toHaveBeenCalledWith(expect.stringContaining("/city"))
  expect(await screen.findByText("Skip requested on /city")).toBeVisible()
  expect(fetcher).toHaveBeenCalledWith(
    "/api/playlists/city/skip",
    expect.objectContaining({ method: "POST" }),
  )
})

it("keeps a new schedule disabled and asks before enabling it", async () => {
  const fetcher = visit("/console/programming", "operator")
  const user = userEvent.setup()
  const input = (await screen.findByLabelText("Schedule JSON")) as HTMLTextAreaElement
  const draft = JSON.parse(input.value)
  expect(draft.enabled).toBe(false)
  const confirm = vi.spyOn(window, "confirm").mockReturnValueOnce(false).mockReturnValueOnce(true)
  await user.clear(input)
  await user.paste(JSON.stringify({ ...draft, enabled: true }))
  const save = screen.getByText("Save schedule")
  await user.click(save)
  expect(fetcher.mock.calls.some(([, i]) => i?.method === "PUT")).toBe(false)
  await user.click(save)
  expect(await screen.findByText("Schedule saved")).toBeVisible()
  expect(confirm).toHaveBeenCalledWith(expect.stringContaining("/radio"))
  const writes = fetcher.mock.calls.filter(([, i]) => i?.method === "PUT")
  expect(writes).toHaveLength(1)
  expect(JSON.parse(String(writes[0][1]?.body))).toEqual({ ...draft, enabled: true })
})

it("keeps an invalid playback order editable in JSON without displaying the wrong selection", async () => {
  visit("/console/programming", "operator")
  const user = userEvent.setup()
  const input = (await screen.findByLabelText("Schedule JSON")) as HTMLTextAreaElement
  const draft = JSON.parse(input.value)
  draft.daily[0].order = "unknown"
  await user.clear(input)
  await user.paste(JSON.stringify(draft))
  expect(screen.getByText(/Check the schedule JSON/)).toBeInTheDocument()
  expect(screen.queryByLabelText("Playback order")).toBeNull()
  await user.click(screen.getByRole("button", { name: "Reset draft" }))
  expect(screen.getByLabelText("Playback order")).toHaveValue("")
})

it("edits one day without overwriting the daily program", async () => {
  const fetcher = visit("/console/programming", "operator")
  const user = userEvent.setup()
  await user.click(await screen.findByRole("button", { name: /sat/i }))
  const label = screen.getByLabelText("Program label")
  await user.clear(label)
  await user.type(label, "Weekend")
  await user.click(screen.getByRole("button", { name: "Save schedule" }))
  await screen.findByText("Schedule saved")
  const request = fetcher.mock.calls.find(([, i]) => i?.method === "PUT")
  const sent = JSON.parse(String(request?.[1]?.body))
  expect(sent.daily[0].label).toBe("Morning")
  expect(sent.weekly.sat[0].label).toBe("Weekend")
  expect(sent.enabled).toBe(false)
})

it("previews the selected order without saving and invalidates results after an edit", async () => {
  const fetcher = visit("/console/programming", "operator")
  const user = userEvent.setup()
  const order = await screen.findByLabelText("Playback order")
  await user.selectOptions(order, "shuffle")
  let finish!: (response: Response) => void
  fetcher.mockImplementationOnce(() => new Promise<Response>((resolve) => (finish = resolve)))
  await user.click(screen.getByRole("button", { name: "Preview 24 hours" }))
  expect(order).toBeDisabled()
  expect(screen.getByRole("button", { name: "Save schedule" })).toBeDisabled()
  expect(fetcher).toHaveBeenLastCalledWith(
    "/api/schedule/preview",
    expect.objectContaining({ method: "POST", body: expect.stringContaining('"order":"shuffle"') }),
  )
  finish(
    Response.json({
      windows: [{ at: "2027-01-01T07:30+00:00", label: "Morning", order: "shuffle", tracks: 0 }],
      remaining: 0,
    }),
  )
  expect(await screen.findByText("No matches · keep current playlist")).toBeVisible()
  expect(order).toBeEnabled()
  await user.selectOptions(order, "sorted")
  expect(screen.queryByLabelText("Schedule preview")).toBeNull()
  expect(fetcher.mock.calls.some(([, init]) => init?.method === "PUT")).toBe(false)
})
