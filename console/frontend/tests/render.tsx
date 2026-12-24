import { createMemoryHistory, createRootRoute, createRouter, RouterProvider } from "@tanstack/react-router"
import { render } from "@testing-library/react"
import type { ReactNode } from "react"

import { SessionProvider } from "@/session"
import { ThemeProvider } from "@/components/shell"

// one router for every test: a root route that shows whatever it is given
let shown: ReactNode = null
const Root = createRootRoute({ component: () => shown })
const router = createRouter({ routeTree: Root, history: createMemoryHistory({ initialEntries: ["/"] }) })

/** Render a page the way the app does: inside the theme, the session and
 * a router, so a page's hooks and links have what they need. */
export function renderPage(ui: ReactNode) {
  shown = ui
  return render(
    <ThemeProvider>
      <SessionProvider>
        <RouterProvider router={router} />
      </SessionProvider>
    </ThemeProvider>,
  )
}
