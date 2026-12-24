import { screen, waitFor } from "@testing-library/react"
import { beforeEach, describe, expect, it, vi } from "vitest"

import { MaintenancePage } from "../src/routes/_app/maintenance"
import { renderPage } from "./render"

beforeEach(() => vi.unstubAllGlobals())

describe("the maintenance page", () => {
  it("shows the problems, the trash and the audit trail", async () => {
    const f = vi.fn(async (url: string) => {
      const p = new URL(url, "http://x").pathname
      if (p === "/api/problems") return new Response(JSON.stringify([{ ref: "/lib/broken.flac", reason: "decoder_failed,eof", at: 1798000000 }]), { status: 200 })
      if (p === "/api/trash") return new Response(JSON.stringify([{ id: "abc", ref: "/lib/gone.flac", at: 1798000100 }]), { status: 200 })
      if (p === "/api/audit") return new Response(JSON.stringify([{ at: 1798000100, action: "delete", target: "/lib/gone.flac", detail: null }]), { status: 200 })
      return new Response("[]", { status: 200 })
    })
    vi.stubGlobal("fetch", f)
    renderPage(<MaintenancePage />)
    await waitFor(() => expect(screen.getByText("broken.flac")).toBeTruthy())
    expect(screen.getByText("decoder_failed,eof")).toBeTruthy()
    // the file is in the trash and named in the audit row
    expect(screen.getAllByText("gone.flac").length).toBeGreaterThan(0)
    expect(screen.getByText("delete")).toBeTruthy()
  })
})
