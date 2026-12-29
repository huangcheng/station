import { screen, waitFor } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { beforeEach, describe, expect, it, vi } from "vitest"

import { LoginPage } from "../src/routes/login"
import { renderPage } from "./render"

beforeEach(() => vi.unstubAllGlobals())

function serve() {
  let signedIn = false
  const f = vi.fn(async (url: string, init?: RequestInit) => {
    const p = new URL(url, "http://x").pathname
    if (p === "/api/session" && signedIn) return Response.json({ authenticated: true, role: "operator" })
    if (p === "/api/session") return new Response('{"error":"unauthorized"}', { status: 401 })
    if (p === "/api/login" && (init?.method ?? "") === "POST") {
      const body = JSON.parse(String(init?.body))
      signedIn = body.username === "cheng" && body.password === "right"
      return signedIn
        ? new Response(null, { status: 204 })
        : new Response(JSON.stringify({ error: "bad_credentials" }), { status: 401 })
    }
    return new Response("[]", { status: 200 })
  })
  vi.stubGlobal("fetch", f)
  return f
}

describe("the sign-in page", () => {
  it("asks for a username and a password, the fields a password manager fills", async () => {
    const f = serve()
    renderPage(<LoginPage />, [{ path: "/console", component: () => <p>Operator dashboard</p> }], "/login")
    const user = userEvent.setup()
    const name = await screen.findByLabelText("Username")
    expect(name).toHaveAttribute("autocomplete", "username")
    expect(screen.getByLabelText("Password")).toHaveAttribute("autocomplete", "current-password")
    await user.type(name, "cheng")
    await user.type(screen.getByLabelText("Password"), "right")
    await user.click(screen.getByRole("button", { name: "Sign in" }))
    // both halves travel, and nothing is said about which one a refusal was about
    await waitFor(() => expect(f.mock.calls.filter(c => (c[1] as RequestInit | undefined)?.method === "POST")).toHaveLength(1))
    const sent = JSON.parse(String((f.mock.calls.find(c => (c[1] as RequestInit | undefined)?.method === "POST")![1] as RequestInit).body))
    expect(sent).toEqual({ username: "cheng", password: "right" })
    expect(await screen.findByText("Operator dashboard")).toBeVisible()
  })

  it("refuses a wrong name or password without saying which", async () => {
    serve()
    renderPage(<LoginPage />, [{ path: "/console", component: () => <p>Operator dashboard</p> }], "/login")
    const user = userEvent.setup()
    await (await screen.findByLabelText("Username"))
    await user.type(screen.getByLabelText("Username"), "admin")
    await user.type(screen.getByLabelText("Password"), "right")
    await user.click(screen.getByRole("button", { name: "Sign in" }))
    await waitFor(() => expect(screen.getByRole("alert").textContent).toMatch(/Check your name, password and authenticator code/i))
    expect(screen.getByRole("alert").textContent).not.toMatch(/username/i)
  })
})
