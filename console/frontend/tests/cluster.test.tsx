import { afterEach, expect, it, vi } from "vitest"
import { render, screen, within, waitFor } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { createMemoryHistory, createRouter, RouterProvider } from "@tanstack/react-router"
import { routeTree } from "../src/routeTree.gen"

afterEach(() => vi.unstubAllGlobals())

const member = {
  id: 7,
  role: "edge",
  revision: 4,
  node: "edge@radio",
  phase: "draining",
  fresh: true,
  mode: "active",
  listeners: 0,
  seen: 1700000000,
}

function visit(members: unknown[], online = true, mounts: { owner: string; mount: string }[] = []) {
  const network = {
    node: "local@radio",
    peers: [
      { node: "peer@radio", configured: true, connected: false },
      { node: member.node, configured: true, connected: true },
    ],
    mounts,
  }
  const fetcher = vi.fn(async (path: string, init?: RequestInit) => {
    if (path === "/api/session") return Response.json({ authenticated: true, role: "operator" })
    if (path === "/api/cluster")
      return Response.json({ network: online ? network : null, members, events: [], persistent: true })
    if (path === "/api/cluster/invite")
      return Response.json({ token: "only-shown-once", expires: 1800000000, node: "peer@radio" })
    if (init?.method === "POST") return Response.json({})
    throw new Error(path)
  })
  vi.stubGlobal("fetch", fetcher)
  const router = createRouter({
    routeTree,
    history: createMemoryHistory({ initialEntries: ["/console/cluster"] }),
  })
  render(<RouterProvider router={router} />)
  return () =>
    fetcher.mock.calls
      .filter(([, i]) => i?.method === "POST")
      .map(([path, i]) => [path, JSON.parse(String(i?.body))])
}

it("invites an observed peer by exact name and clears the single-use token on dismissal", async () => {
  const user = userEvent.setup()
  const writes = visit([member])
  await user.click(await screen.findByRole("button", { name: "Invite" }))
  expect(screen.getByLabelText("Node name")).toHaveValue("peer@radio")
  await user.click(screen.getByRole("button", { name: "Create invitation" }))
  expect(await screen.findByText("only-shown-once")).toBeVisible()
  expect(writes()).toEqual([["/api/cluster/invite", { node: "peer@radio", role: "edge" }]])
  await user.click(screen.getByRole("button", { name: "Done" }))
  expect(screen.queryByText("only-shown-once")).toBeNull()
})

it.each([
  ["pending", "Approve"],
  ["active", "Drain"],
  ["draining", "Resume"],
  ["invited", "Cancel invitation"],
])("requires confirmation before changing a %s membership", async (phase, button) => {
  const user = userEvent.setup()
  const writes = visit([{ ...member, phase, expires: 1800000000 }])
  await user.click(await screen.findByRole("button", { name: button }))
  await user.click(screen.getByRole("button", { name: "Cancel" }))
  expect(writes()).toEqual([])
  await user.click(screen.getByRole("button", { name: button }))
  const dialog = within(screen.getByRole("dialog"))
  expect(dialog.getByText(member.node)).toBeVisible()
  await user.click(dialog.getByRole("button", { name: button }))
  await waitFor(() =>
    expect(writes()).toEqual([
      ["/api/cluster/7/" + (phase === "invited" ? "revoke" : button.toLowerCase()), { revision: 4 }],
    ]),
  )
})

it("requires a current drain report with zero listeners and preserves unknown connectivity", async () => {
  visit(
    [
      member,
      { ...member, id: 8, node: "done@radio", mode: "draining" },
      { ...member, id: 9, node: "stale@radio", mode: null, listeners: null, fresh: false },
    ],
    false,
  )
  expect(await screen.findByText("Network unavailable")).toBeVisible()
  expect(screen.getAllByText("Drained")).toHaveLength(1)
  expect(screen.getAllByText("Drain requested")).toHaveLength(2)
  expect(screen.getAllByText("Link unknown")).toHaveLength(3)
  expect(screen.getByText("Unknown")).toBeVisible()
  expect(screen.getByRole("button", { name: "Invite node" })).toBeDisabled()
  expect(screen.getByRole("button", { name: "Remove node edge@radio" })).toBeDisabled()
})

it("binds a hybrid invitation to its workload and does not offer origin drain", async () => {
  const user = userEvent.setup()
  const writes = visit([{ ...member, role: "origin", phase: "active" }])
  await screen.findByText("origin")
  expect(screen.queryByRole("button", { name: "Drain" })).toBeNull()
  await user.click(screen.getByRole("button", { name: "Invite" }))
  await user.click(screen.getByRole("radio", { name: /hybrid/i }))
  await user.click(screen.getByRole("button", { name: "Create invitation" }))
  expect(await screen.findByText("only-shown-once")).toBeVisible()
  expect(writes()).toEqual([["/api/cluster/invite", { node: "peer@radio", role: "hybrid" }]])
  expect(screen.getByText("STATION_MANAGED_ROLE=hybrid")).toBeVisible()
})

it("confirms the exact node and hosted mounts before removing a connected peer", async () => {
  const user = userEvent.setup()
  const writes = visit([{ ...member, role: "hybrid", phase: "revoked", revision: 2 }], true, [
    { owner: member.node, mount: "/music" },
  ])
  expect(await screen.findByText("Invitation canceled")).toBeVisible()
  expect(screen.getByText(/connects independently/)).toBeVisible()
  expect(screen.queryByText(/Credential revoked/)).toBeNull()
  await user.click(screen.getByRole("button", { name: "Remove node edge@radio" }))
  const dialog = within(screen.getByRole("dialog"))
  expect(dialog.getByText(/\/music/)).toBeVisible()
  const confirm = dialog.getByRole("button", { name: "Remove node" })
  const input = dialog.getByRole("textbox")
  await user.type(input, "edge@radi")
  expect(confirm).toBeDisabled()
  expect(writes()).toEqual([])
  await user.type(input, "o")
  await user.click(confirm)
  await screen.findByText(/removed from the fleet/)
  expect(writes()).toEqual([
    [
      "/api/cluster/remove",
      { node: member.node, member_id: 7, revision: 2, mounts: ["/music"], record_only: false },
    ],
  ])
})

it("allows canceling or removing a configured unmanaged peer", async () => {
  const user = userEvent.setup()
  const writes = visit([])
  const button = await screen.findByRole("button", { name: "Remove node peer@radio" })
  await user.click(button)
  await user.click(screen.getByRole("button", { name: "Cancel" }))
  expect(writes()).toEqual([])
  await user.click(button)
  await user.type(screen.getByRole("textbox"), "peer@radio")
  await user.click(screen.getByRole("button", { name: "Remove node" }))
  expect(writes()).toEqual([
    [
      "/api/cluster/remove",
      { node: "peer@radio", member_id: null, revision: null, mounts: [], record_only: false },
    ],
  ])
})

it("clears an expired invitation without asking for a peer disconnect", async () => {
  const user = userEvent.setup()
  const writes = visit([{ ...member, phase: "expired", node: "unused@radio", revision: 2 }])
  await user.click(await screen.findByRole("button", { name: "Remove record unused@radio" }))
  expect(screen.queryByRole("textbox")).toBeNull()
  await user.click(screen.getByRole("button", { name: "Remove record" }))
  expect(writes()).toEqual([
    [
      "/api/cluster/remove",
      { node: "unused@radio", member_id: 7, revision: 2, mounts: [], record_only: true },
    ],
  ])
})

it.each(["operator", "observer"])(
  "shows the cluster management shortcut only to operators (%s)",
  async (role) => {
    vi.stubGlobal("fetch", async (path: string) => {
      if (path === "/api/session") return Response.json({ authenticated: true, role })
      if (path === "/api/network/history") return Response.json([])
      if (path === "/api/network")
        return Response.json({ node: "local@radio", peers: [], mounts: [], memory_bytes: 128 })
      throw new Error(path)
    })
    const router = createRouter({
      routeTree,
      history: createMemoryHistory({ initialEntries: ["/console/network"] }),
    })
    render(<RouterProvider router={router} />)
    await screen.findByText("No peers configured or connected.")
    const link = screen.queryByRole("link", { name: "Manage cluster" })
    if (role === "operator") expect(link).toHaveAttribute("href", "/console/cluster")
    else expect(link).toBeNull()
  },
)
