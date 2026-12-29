import { afterEach, expect, it, vi } from "vitest"
import { render, screen, waitFor } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { createMemoryHistory, createRouter, RouterProvider } from "@tanstack/react-router"
import { routeTree } from "../src/routeTree.gen"

afterEach(() => {
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})
function visit(path: string) {
  const writes: unknown[] = []
  const calls: string[] = []
  vi.stubGlobal("fetch", async (url: string, init?: RequestInit) => {
    calls.push(url)
    if (init?.method === "PUT") {
      writes.push([url, JSON.parse(String(init.body))])
      return Response.json({})
    }
    if (url === "/api/session") return Response.json({ authenticated: true, role: "operator" })
    if (url === "/api/routes")
      return Response.json({ rules: [], known: ["/main", "/reserve"], online: true, available: true })
    if (url === "/api/fleet")
      return Response.json({
        network: { node: "home@radio", peers: [{ node: "edge@radio", connected: true }], mounts: [] },
        at: 100,
        profiles: {},
        members: {
          "edge@radio": {
            role: "edge",
            phase: "active",
            mode: "active",
            listeners: 0,
            metrics: { cpu: 14.5, rtt_ms: 42 },
          },
        },
      })
    if (url.startsWith("/api/fleet/history")) return Response.json([])
    if (url === "/api/availability")
      return Response.json({
        status: "Unknown",
        days: [{ end: 120, samples: 0, healthy: null }],
        at: null,
        probes: 0,
      })
    throw new Error(url)
  })
  const router = createRouter({ routeTree, history: createMemoryHistory({ initialEntries: [path] }) })
  render(<RouterProvider router={router} />)
  return { writes, calls }
}
it("inspects a real peer report and saves its routing profile", async () => {
  const user = userEvent.setup()
  const { writes } = visit("/console/fleet")
  await user.click(await screen.findByRole("button", { name: /edge@radio/ }))
  expect(screen.getByText("14.5%")).toBeVisible()
  expect(screen.getByText("42 ms")).toBeVisible()
  await user.type(screen.getByLabelText("Region"), "East")
  await user.selectOptions(screen.getByLabelText("Maintenance"), "1800")
  await user.click(screen.getByRole("button", { name: "Save profile" }))
  await waitFor(() =>
    expect(writes).toEqual([
      [
        "/api/fleet/profile",
        expect.objectContaining({ node: "edge@radio", region: "East", maintenance_until: 1900 }),
      ],
    ]),
  )
})
it("requires confirmation before publishing the selected source and standby", async () => {
  const user = userEvent.setup()
  const { writes } = visit("/console/routing")
  vi.spyOn(window, "confirm").mockReturnValueOnce(false).mockReturnValueOnce(true)
  const add = await screen.findByRole("button", { name: "New channel" })
  await waitFor(() => expect(add).toBeEnabled())
  await user.click(add)
  await user.type(screen.getByLabelText("Channel ID"), "fm")
  await user.type(screen.getByLabelText("Public name"), "City")
  await user.type(screen.getByLabelText("Primary mount"), "/main")
  await user.type(screen.getByLabelText("Standby mount"), "/reserve")
  await user.click(screen.getByLabelText("Publish in Station Radio"))
  const save = screen.getByRole("button", { name: "Save routing" })
  await user.click(save)
  expect(writes).toHaveLength(0)
  await user.click(save)
  await waitFor(() =>
    expect(writes).toEqual([
      [
        "/api/routes",
        expect.objectContaining({
          enabled: true,
          name: "fm",
          primary: "/main",
          standby: "/reserve",
          revision: 0,
        }),
      ],
    ]),
  )
})
it("reports missing availability without an operator session", async () => {
  const { calls } = visit("/availability")
  await screen.findByText("Unknown")
  expect(screen.getByText("—")).toBeVisible()
  expect(calls).toEqual(["/api/availability"])
})
