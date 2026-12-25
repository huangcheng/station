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
export function renderPage(
  ui: ReactNode,
  routes: { path: string; component: () => ReactNode }[] = [],
  at = "/",
) {
  // the app's shape: a pathless _app layout over an index and the pages
  const Root = createRootRoute({ component: () => <Outlet /> })
  // the page under test is a top-level route at `at`, like the app's /login
  // when it is not under _app; under _app it is the index
  const App = createRoute({ getParentRoute: () => Root, id: "_app", component: () => <Outlet /> })
  const index = createRoute({ getParentRoute: () => App, path: "/", component: () => ui })
  const top = createRoute({ getParentRoute: () => Root, path: at === "/" ? "/login" : at, component: () => ui })
  const children = [index, ...routes.map((r) => createRoute({ getParentRoute: () => App, path: r.path, component: r.component }))]
  // "/" is the app's index under _app, so a sign-in that navigates there
  // lands on a real route, as it does in the app
  const tree = Root.addChildren([top, App.addChildren(children)])
  const router = createRouter({ routeTree: tree, history: createMemoryHistory({ initialEntries: [at] }) })
  return render(
    <ThemeProvider>
      <SessionProvider>
        <RouterProvider router={router} />
      </SessionProvider>
    </ThemeProvider>,
  )
}
