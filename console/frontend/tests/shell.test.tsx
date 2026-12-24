import { render, screen, waitFor } from "@testing-library/react"
import { beforeEach, describe, expect, it, vi } from "vitest"
import { SessionLost } from "../src/api"
import { SessionProvider, useSession } from "../src/session"

function Probe() {
  const s = useSession()
  return <span>session:{s.state}</span>
}

beforeEach(() => vi.unstubAllGlobals())

describe("the session", () => {
  it("starts anonymous when the console says so", async () => {
    vi.stubGlobal("fetch", vi.fn(async () => new Response('{"error":"unauthorized"}', { status: 401 })))
    render(
      <SessionProvider>
        <Probe />
      </SessionProvider>,
    )
    await waitFor(() => expect(screen.getByText("session:anonymous")).toBeTruthy())
  })

  it("is signed in when the console says so", async () => {
    vi.stubGlobal("fetch", vi.fn(async () => new Response('{"authenticated":true}', { status: 200 })))
    render(
      <SessionProvider>
        <Probe />
      </SessionProvider>,
    )
    await waitFor(() => expect(screen.getByText("session:signed-in")).toBeTruthy())
  })

  it("flips to anonymous when a request loses the session", async () => {
    const f = vi
      .fn()
      .mockResolvedValueOnce(new Response('{"authenticated":true}', { status: 200 }))
      .mockResolvedValueOnce(new Response('{"error":"unauthorized"}', { status: 401 }))
    vi.stubGlobal("fetch", f)
    let probe: ReturnType<typeof useSession> | null = null
    function Probe2() {
      probe = useSession()
      return null
    }
    render(
      <SessionProvider>
        <Probe2 />
      </SessionProvider>,
    )
    await waitFor(() => expect(probe!.state).toBe("signed-in"))
    await expect(probe!.get("/api/playlists")).rejects.toBeInstanceOf(SessionLost)
    await waitFor(() => expect(probe!.state).toBe("anonymous"))
  })
})
