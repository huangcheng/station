import { createMemoryHistory, createRouter, RouterProvider } from "@tanstack/react-router"
import { fireEvent, render, screen, within } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { afterEach, expect, it, vi } from "vitest"
import { routeTree } from "../src/routeTree.gen"

afterEach(() => {
  vi.unstubAllGlobals()
  document.cookie = "sidebar_state=; max-age=0; path=/"
})

function visit(role: string) {
  const api = vi.fn(async (path: string) => {
    if (path === "/api/session") return Response.json({ authenticated: true, role })
    if (path === "/api/network")
      return Response.json({
        node: "main@radio",
        peers: [],
        memory_bytes: 1048576,
        mounts: [{ mount: "/test", owner: "main@radio", listeners: 4, peak: 8 }],
      })
    if (path === "/api/network/history")
      return Response.json([
        { at: 120, listeners: 8 },
        { at: 90, listeners: null },
        { at: 60, listeners: 0 },
      ])
    if (path === "/status-json.xsl") return Response.json({ icestats: { source: null } })
    if (path === "/api/playlists") return Response.json([])
    throw new Error(path)
  })
  vi.stubGlobal("fetch", api)
  const router = createRouter({
    routeTree,
    history: createMemoryHistory({ initialEntries: ["/console/network"] }),
  })
  render(<RouterProvider router={router} />)
  return router
}

it("keeps live counts, zero observations and missing reports distinct for an observer", async () => {
  vi.stubGlobal("innerWidth", 800)
  const user = userEvent.setup()
  visit("observer")
  const chart = await screen.findByRole("slider", { name: "Recent listener counts" })
  expect(chart).toHaveAttribute("aria-valuetext", expect.stringContaining("8 listening"))
  fireEvent.change(chart, { target: { value: "1" } })
  expect(chart).toHaveAttribute("aria-valuetext", expect.stringContaining("Unavailable"))
  fireEvent.change(chart, { target: { value: "0" } })
  expect(chart).toHaveAttribute("aria-valuetext", expect.stringContaining("0 listening"))
  expect(screen.getByText(/Average 4.0 · 2 valid samples · 1 unavailable/)).toBeVisible()
  await user.click(screen.getByRole("button", { name: "This tab" }))
  expect(await screen.findByRole("slider")).toHaveAttribute(
    "aria-valuetext",
    expect.stringContaining("4 listening"),
  )
  await user.keyboard("{Control>}k{/Control}")
  expect(screen.queryByRole("dialog")).toBeNull()
  expect(screen.queryByRole("button", { name: "Find a page" })).toBeNull()
  expect(screen.queryByRole("link", { name: "Manage cluster" })).toBeNull()
  expect(screen.queryByRole("navigation", { name: "Console pages" })).toBeNull()
})

it("marks only the current page in compact navigation and opens Status with its hash", async () => {
  vi.stubGlobal("innerWidth", 800)
  const user = userEvent.setup()
  const router = visit("operator")
  const pages = () => within(screen.getByRole("navigation", { name: "Console pages" }))
  await screen.findByRole("navigation", { name: "Console pages" })
  expect(pages().getAllByRole("link")).toHaveLength(6)
  expect(pages().getByRole("link", { current: "page" })).toHaveTextContent("Fleet")
  const views = within(screen.getByRole("navigation", { name: "Fleet views" }))
  expect(views.getByRole("link", { current: "page" })).toHaveTextContent("Network")
  expect(views.getByRole("link", { name: "Manage cluster" })).toHaveAttribute("href", "/console/cluster")
  await user.click(pages().getByRole("link", { name: "Status" }))
  expect(await screen.findByRole("heading", { name: "Status" })).toBeVisible()
  expect(router.state.location.href).toBe("/console#status")
  expect(pages().getByRole("link", { current: "page" })).toHaveTextContent("Status")
})

it("navigates by keyboard to the status hash and retains the collapsed sidebar", async () => {
  vi.stubGlobal(
    "ResizeObserver",
    class {
      observe() {}
      unobserve() {}
      disconnect() {}
    },
  )
  const user = userEvent.setup()
  const router = visit("operator")
  await user.click(await screen.findByRole("button", { name: "Toggle Sidebar" }))
  await user.keyboard("{Control>}k{/Control}")
  const menu = within(await screen.findByRole("dialog"))
  for (const view of ["Programming", "Maintenance", "Logs", "Network", "Cluster"]) {
    expect(menu.getByRole("option", { name: new RegExp(view) })).toBeVisible()
  }
  await user.type(menu.getByRole("combobox"), "Status{Enter}")
  expect(await screen.findByRole("heading", { name: "Status" })).toBeVisible()
  expect(router.state.location.href).toBe("/console#status")
  expect(document.querySelector('[data-slot="sidebar"]')).toHaveAttribute("data-state", "collapsed")
  await user.click(screen.getByText("Skip to content"))
  expect(document.getElementById("main-content")).toHaveFocus()
  expect(router.state.location.href).toBe("/console#status")
})
