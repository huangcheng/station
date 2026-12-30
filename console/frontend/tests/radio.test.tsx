import { afterEach, expect, it, vi } from "vitest"
import { render, screen, waitFor } from "@testing-library/react"
import userEvent from "@testing-library/user-event"
import { createMemoryHistory, createRouter, RouterProvider } from "@tanstack/react-router"
import { routeTree } from "../src/routeTree.gen"
import { channelsFromStatus } from "../src/radio/channels"

afterEach(() => {
  vi.unstubAllGlobals()
  localStorage.clear()
})

it("keeps unavailable counts distinct from zero and ignores non-local stream URLs", () => {
  expect(channelsFromStatus({ icestats: { source: null } })).toEqual([])
  expect(channelsFromStatus({ icestats: { source: { mount: "/live", listeners: 0 } } })[0].listeners).toBe(0)
  const rows = channelsFromStatus({
    icestats: {
      source: [
        { mount: "/second", listenurl: "http://internal.invalid/stream" },
        { mount: "//outside.invalid" },
        { mount: "/../bad" },
      ],
    },
  })
  expect(rows).toHaveLength(1)
  expect(rows[0].listeners).toBeNull()
  expect(JSON.stringify(rows)).not.toContain("internal.invalid")
})

it("plays without a session or WebGL and closes the old stream on a channel switch", async () => {
  const fetcher = vi.fn(async () =>
    Response.json({
      icestats: {
        source: [
          { mount: "/city", title: "Morning" },
          { mount: "/bay", title: "Evening" },
        ],
      },
    }),
  )
  vi.stubGlobal("fetch", fetcher)
  const opened: string[] = []
  const closed: string[] = []
  vi.stubGlobal(
    "Audio",
    class {
      src = ""
      onplaying?: () => void
      async play() {
        opened.push(this.src)
        this.onplaying?.()
      }
      pause() {
        closed.push(this.src)
      }
      load() {}
      removeAttribute() {}
    },
  )
  const router = createRouter({
    routeTree,
    history: createMemoryHistory({ initialEntries: ["/listen/bay"] }),
  })
  render(<RouterProvider router={router} />)
  const user = userEvent.setup()
  await screen.findByRole("heading", { name: "Evening" })
  expect(opened).toEqual([])
  await user.click(screen.getByRole("button", { name: "Listen" }))
  await user.click(screen.getByRole("button", { name: /city Morning/ }))
  expect(opened).toEqual([location.origin + "/bay", location.origin + "/city"])
  expect(closed).toEqual([location.origin + "/bay"])
  await user.click(screen.getByText("Open 3D studio"))
  await screen.findByText("3D unavailable")
  expect(screen.queryByText("Skip for everyone")).toBeNull()
  await user.click(screen.getByText("Stop"))
  await waitFor(() => expect(closed).toEqual(opened))
  expect(fetcher).toHaveBeenCalledTimes(2)
  expect(fetcher).toHaveBeenCalledWith("/api/channels", expect.objectContaining({ credentials: "omit" }))
  expect(fetcher).toHaveBeenCalledWith("/status-json.xsl", expect.objectContaining({ credentials: "omit" }))
})

it("steps through live channels only, without auto-playing, and restores the previous volume", async () => {
  vi.stubGlobal("fetch", async (url: string) =>
    Response.json(
      url === "/api/channels"
        ? [{ name: "quiet", label: "Quiet", mount: null }]
        : {
            icestats: {
              source: [
                { mount: "/city", title: "Morning", listeners: 0 },
                { mount: "/bay", title: "Evening" },
                { mount: "/hill", title: "Night" },
              ],
            },
          },
    ),
  )
  const audio = vi.fn()
  vi.stubGlobal("Audio", audio)
  localStorage.setItem("radio-volume", "0.42")
  const router = createRouter({ routeTree, history: createMemoryHistory({ initialEntries: ["/"] }) })
  render(<RouterProvider router={router} />)
  const user = userEvent.setup()
  const button = (name: string) => screen.getByRole("button", { name })
  await screen.findByRole("heading", { name: "Morning" })
  expect(document.title).toContain("Station FM")
  expect(button("Quiet Offline")).toHaveAttribute("aria-pressed", "false")
  await user.click(button("Previous channel"))
  expect(button("hill Night")).toHaveAttribute("aria-pressed", "true")
  await user.click(button("Next channel"))
  expect(button("city Morning")).toHaveAttribute("aria-pressed", "true")
  expect(screen.getByText("0 listening")).toBeVisible()
  await user.click(button("Mute"))
  expect(screen.getByLabelText("Volume")).toHaveValue("0")
  await user.click(button("Unmute"))
  expect(screen.getByLabelText("Volume")).toHaveValue("0.42")
  expect(audio).not.toHaveBeenCalled()
})
