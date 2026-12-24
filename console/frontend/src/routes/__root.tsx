import { createRootRoute, Outlet } from "@tanstack/react-router"
import { ThemeProvider } from "@/components/shell"
import { SessionProvider } from "@/session"

export const Route = createRootRoute({
  component: () => (
    <ThemeProvider>
      <SessionProvider>
        <Outlet />
      </SessionProvider>
    </ThemeProvider>
  ),
})
