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
