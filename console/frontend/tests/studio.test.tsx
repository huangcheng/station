import { screen, waitFor } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { afterEach, describe, expect, it, vi } from "vitest"
import { renderPage } from "./render"
import { StatusPage } from "../src/routes/_app/console"

function setup(sources: unknown = null) {
  let title = "First track"
  const api = vi.fn(async (path: string, init: RequestInit) => {
    if (path === "/status-json.xsl") return Response.json({ icestats: { source: sources } })
    if (path === "/api/session") return Response.json({ authenticated: true })
    if (path === "/api/playlists/city/skip" && init.method === "POST") {
      title = "Second track"
      return new Response(null, { status: 204 })
    }
    if (path !== "/api/playlists") throw new Error(path)
    return Response.json([
      { name: "quiet", status: "stopped", mount: "/off", listeners: 0, now: null },
      {
        name: "city",
        status: "playing",
        mount: "/city.mp3",
        listeners: 9,
        now: { title, artist: "DJ", since_ms: 67000 },
      },
    ])
  })
  const audio = {
    src: "",
    play: vi.fn(async () => {
      audio.onplaying?.()
    }),
    pause: vi.fn(),
    removeAttribute: vi.fn(),
    load: vi.fn(),
    onplaying: null as (() => void) | null,
  }
  vi.stubGlobal(
    "Audio",
    class {
      constructor() {
        return audio
      }
    },
  )
  vi.stubGlobal("fetch", api)
  renderPage(<StatusPage />, [], "/console")
  return { api, audio, user: userEvent.setup() }
}

afterEach(() => vi.unstubAllGlobals())

describe("broadcast studio", () => {
  it("keeps controls usable without WebGL and sends skips only to the selected playing playlist", async () => {
    const { api, user } = setup()
    expect(await screen.findByText(/3D view unavailable/)).toBeVisible()
    expect(await screen.findByRole("heading", { name: "First track" })).toBeVisible()
    expect(screen.getByText(/9 listening/)).toBeVisible()
    expect(screen.getByText("1:07 elapsed")).toBeVisible()
    await user.click(screen.getByRole("button", { name: "Skip for everyone on city" }))
    expect(api).toHaveBeenCalledWith("/api/playlists/city/skip", expect.objectContaining({ method: "POST" }))
    expect(await screen.findByRole("heading", { name: "Second track" })).toBeVisible()
    await user.selectOptions(screen.getByLabelText("Channel"), "/off")
    expect(screen.getByRole("button", { name: "Skip for everyone on quiet" })).toBeDisabled()
    expect(screen.getByRole("button", { name: "Listen" })).toBeDisabled()
  })

  it("monitors public mounts without granting them playlist controls", async () => {
    const { user, api, audio } = setup([
      { mount: "/city.mp3", title: "Public title", listeners: 9 },
      { mount: "/edge", title: "Remote show", listeners: 2 },
      { mount: "/off", title: "Guest live", listeners: 1 },
    ])
    await screen.findByRole("heading", { name: "First track" })
    expect(screen.getAllByRole("option")).toHaveLength(3)
    expect(api).toHaveBeenCalledWith("/status-json.xsl", expect.objectContaining({ credentials: "omit" }))
    await user.selectOptions(screen.getByLabelText("Channel"), "/edge")
    expect(screen.getByRole("heading", { name: "Remote show" })).toBeVisible()
    expect(screen.queryByText(/elapsed/)).toBeNull()
    expect(screen.queryByRole("button", { name: /Skip/ })).toBeNull()
    await user.click(screen.getByRole("button", { name: "Listen" }))
    expect(audio.src).toBe(window.location.origin + "/edge")
    await user.selectOptions(screen.getByLabelText("Channel"), "/off")
    expect(screen.getByRole("heading", { name: "Guest live" })).toBeVisible()
    expect(screen.queryByRole("button", { name: /Skip/ })).toBeNull()
    expect(audio.pause).toHaveBeenCalledOnce()
    expect(api.mock.calls.some(([, init]) => init.method === "POST")).toBe(false)
  })

  it("opens the mount only on request and disconnects on a channel change and exit", async () => {
    const { api, user, audio } = setup()
    const listen = await screen.findByRole("button", { name: "Listen" })
    expect(audio.play).not.toHaveBeenCalled()
    await user.click(listen)
    expect(audio.src).toBe(window.location.origin + "/city.mp3")
    expect(audio.play).toHaveBeenCalledOnce()
    expect(await screen.findByRole("button", { name: "Stop listening" })).toBeEnabled()
    await user.selectOptions(screen.getByLabelText("Channel"), "/off")
    expect(audio.pause).toHaveBeenCalledOnce()
    expect(audio.removeAttribute).toHaveBeenCalledWith("src")
    expect(audio.load).toHaveBeenCalledOnce()
    await user.selectOptions(screen.getByLabelText("Channel"), "/city.mp3")
    expect(audio.play).toHaveBeenCalledOnce()
    await user.click(screen.getByRole("button", { name: "Listen" }))
    await user.click(screen.getByRole("link", { name: "Status" }))
    await waitFor(() => expect(audio.pause).toHaveBeenCalledTimes(2))
    expect(api.mock.calls.some(([, init]) => init.method === "POST")).toBe(false)
  })
  it("releases an unplayable stream and allows a fresh retry without affecting the broadcast", async () => {
    const { api, user, audio } = setup()
    audio.play.mockRejectedValueOnce(new Error("Unsupported stream"))
    await user.click(await screen.findByRole("button", { name: "Listen" }))
    expect(await screen.findByRole("alert")).toHaveTextContent("could not be played")
    expect(audio.removeAttribute).toHaveBeenCalledWith("src")
    expect(audio.load).toHaveBeenCalledOnce()
    await user.click(screen.getByRole("button", { name: "Listen" }))
    await user.click(await screen.findByRole("button", { name: "Stop listening" }))
    expect(audio.load).toHaveBeenCalledTimes(2)
    expect(api.mock.calls.some(([, init]) => init.method === "POST")).toBe(false)
    expect(screen.getByRole("heading", { name: "First track" })).toBeVisible()
  })
})
