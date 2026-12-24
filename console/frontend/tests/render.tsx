import { createMemoryHistory, createRootRoute, createRoute, createRouter, Outlet, RouterProvider } from "@tanstack/react-router"
import { render } from "@testing-library/react"
import type { ReactNode } from "react"

import { SessionProvider } from "@/session"
import { ThemeProvider } from "@/components/shell"

/**
 * Render a page the way the app does: inside the theme, the session and
 * a router, so a page's hooks and links have what they need.
 *
 * `routes` are real route files to mount as the root's children, so a
 * link on the page under test can be followed to them. The page under
 * test itself is shown at `at` when no route matches it, which is how a
 * page is tested on its own.
 */
export function renderPage(ui: ReactNode, routes: { path: string; component: () => ReactNode }[] = [], at = "/") {
  // the app's shape: a pathless _app layout over an index and the pages
  const Root = createRootRoute({ component: () => <Outlet /> })
  const App = createRoute({ getParentRoute: () => Root, id: "_app", component: () => <Outlet /> })
  const index = createRoute({ getParentRoute: () => App, path: "/", component: () => ui })
  const children = [index, ...routes.map((r) => createRoute({ getParentRoute: () => App, path: r.path, component: r.component }))]
  const router = createRouter({ routeTree: Root.addChildren([App.addChildren(children)]), history: createMemoryHistory({ initialEntries: [at] }) })
  return render(
    <ThemeProvider>
      <SessionProvider>
        <RouterProvider router={router} />
      </SessionProvider>
    </ThemeProvider>,
  )
}
