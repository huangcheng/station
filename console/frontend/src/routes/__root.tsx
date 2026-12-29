import { createRootRoute, Outlet, useMatches } from "@tanstack/react-router"
import { ThemeProvider } from "@/components/shell"
import { SessionProvider } from "@/session"

export const Route = createRootRoute({
  component: function Root() {
    const publicRadio = useMatches({
      select: (matches) => {
        const pathname = matches.at(-1)?.pathname
        return pathname === "/" || pathname === "/availability" || pathname?.startsWith("/listen/")
      },
    })
    return (
      <ThemeProvider>
        {publicRadio ? (
          <Outlet />
        ) : (
          <SessionProvider>
            <Outlet />
          </SessionProvider>
        )}
      </ThemeProvider>
    )
  },
})
