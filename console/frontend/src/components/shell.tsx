/** The console's shell: the sidebar, the utility header, and the page
 * introduction, in the janus layout. Deep-ink navigation, chartreuse
 * selected state, one h1 per page in the content column. */

import { createContext, useCallback, useContext, useMemo, useState, type ReactNode } from "react"
import { Link, useLocation } from "@tanstack/react-router"
import { Moon, Radio, Sun } from "lucide-react"

import { useSession } from "@/session"
import { cn } from "@/lib/utils"
import { Button } from "@/components/ui/button"
import { Separator } from "@/components/ui/separator"
import { Skeleton } from "@/components/ui/skeleton"
import { Alert } from "@/components/ui/alert"
import {
  Sidebar,
  SidebarContent,
  SidebarGroup,
  SidebarGroupContent,
  SidebarGroupLabel,
  SidebarHeader,
  SidebarInset,
  SidebarMenu,
  SidebarMenuButton,
  SidebarMenuItem,
  SidebarProvider,
  SidebarTrigger,
} from "@/components/ui/sidebar"

// ---------- theme ----------

type Theme = "light" | "dark"

const THEME_COLORS: Record<Theme, string> = {
  light: "#f3f5f7",
  dark: "#090c13",
}

const ThemeContext = createContext<{ theme: Theme; toggle: () => void } | null>(null)

/** Owns the light/dark class for the whole console. */
export function ThemeProvider({ children }: { children: ReactNode }) {
  const [theme, setTheme] = useState<Theme>(() =>
    document.documentElement.classList.contains("dark") ? "dark" : "light",
  )
  const toggle = useCallback(() => {
    const next: Theme = document.documentElement.classList.contains("dark") ? "light" : "dark"
    document.documentElement.classList.toggle("dark", next === "dark")
    document.getElementById("theme-color")?.setAttribute("content", THEME_COLORS[next])
    try {
      localStorage.setItem("station-theme", next)
    } catch {}
    setTheme(next)
  }, [])
  const value = useMemo(() => ({ theme, toggle }), [theme, toggle])
  return <ThemeContext.Provider value={value}>{children}</ThemeContext.Provider>
}

export function useTheme() {
  const ctx = useContext(ThemeContext)
  if (!ctx) throw new Error("useTheme must be used inside <ThemeProvider>")
  return ctx
}

export function ThemeToggle() {
  const { theme, toggle } = useTheme()
  return (
    <Button variant="ghost" size="icon" onClick={toggle} aria-label="Toggle theme">
      <span className="relative grid size-4 place-items-center">
        <Moon
          className={
            "col-start-1 row-start-1 size-4 transition-[opacity,scale,filter] duration-200 " +
            (theme === "light" ? "scale-100 opacity-100 blur-0" : "scale-[0.25] opacity-0 blur-[4px]")
          }
        />
        <Sun
          className={
            "col-start-1 row-start-1 size-4 transition-[opacity,scale,filter] duration-200 " +
            (theme === "dark" ? "scale-100 opacity-100 blur-0" : "scale-[0.25] opacity-0 blur-[4px]")
          }
        />
      </span>
    </Button>
  )
}

// ---------- navigation ----------

export type NavGroup = "Overview" | "Configure" | "Observe" | "System"

const NAV: { group: NavGroup; name: string; path: string }[] = [
  { group: "Overview", name: "Status", path: "/" },
  { group: "Configure", name: "Playlists", path: "/playlists" },
  { group: "Configure", name: "Library", path: "/library" },
  { group: "Observe", name: "Logs", path: "/logs" },
  { group: "System", name: "Maintenance", path: "/maintenance" },
]

function BrandMark() {
  return (
    <div className="flex items-center gap-3">
      <span className="grid size-11 place-items-center rounded-[14px] bg-sidebar-primary text-sidebar-primary-foreground ring-1 ring-sidebar-border shadow-sm">
        <Radio className="size-5" aria-hidden />
      </span>
      <div className="flex flex-col gap-1">
        <span className="text-[21px] leading-none font-semibold tracking-[-0.045em]">Station</span>
        <span className="font-mono text-[9px] tracking-[0.12em] text-sidebar-foreground/55 uppercase">console</span>
      </div>
    </div>
  )
}

function AppSidebar() {
  const pathname = useLocation({ select: (s) => s.pathname })
  const { logout } = useSession()
  const groups = useMemo(() => [...new Set(NAV.map((n) => n.group))], [])

  // The guard under _app does the navigating once the session is gone,
  // and remembers the page the operator was on. Navigating here as well
  // would race it and record the sign-in page as the place to return to.
  const signOut = () => logout()

  return (
    <Sidebar className="border-sidebar-border">
      <SidebarHeader className="border-b border-sidebar-border px-5 py-6">
        <BrandMark />
      </SidebarHeader>
      <SidebarContent className="gap-2 py-4">
        {groups.map((group) => (
          <SidebarGroup key={group} className="px-3 py-1">
            <SidebarGroupLabel className="h-7 px-2 font-mono text-[9px] font-medium tracking-[0.13em] text-sidebar-foreground/55 uppercase">
              {group}
            </SidebarGroupLabel>
            <SidebarGroupContent>
              <SidebarMenu>
                {NAV.filter((n) => n.group === group).map((n) => (
                  <SidebarMenuItem key={n.path}>
                    <SidebarMenuButton asChild isActive={pathname === n.path}>
                      <Link to={n.path}>{n.name}</Link>
                    </SidebarMenuButton>
                  </SidebarMenuItem>
                ))}
              </SidebarMenu>
            </SidebarGroupContent>
          </SidebarGroup>
        ))}
      </SidebarContent>
      <SidebarGroup className="mt-auto px-3 pb-4">
        <SidebarGroupContent>
          <SidebarMenu>
            <SidebarMenuItem>
              <SidebarMenuButton onClick={signOut}>Sign out</SidebarMenuButton>
            </SidebarMenuItem>
          </SidebarMenu>
        </SidebarGroupContent>
      </SidebarGroup>
    </Sidebar>
  )
}

// ---------- the page frame ----------

export function Layout({
  children,
  title,
  description,
  actions,
  group,
}: {
  children: ReactNode
  title: string
  description?: string
  actions?: ReactNode
  group: NavGroup
}) {
  return (
    <SidebarProvider>
      <a
        href="#main-content"
        className="sr-only focus:not-sr-only focus:fixed focus:top-3 focus:left-3 focus:z-50 focus:rounded-md focus:bg-primary focus:px-4 focus:py-2 focus:text-sm focus:font-medium focus:text-primary-foreground"
      >
        Skip to content
      </a>
      <AppSidebar />
      <SidebarInset>
        <header className="sticky top-0 z-20 flex min-h-14 shrink-0 flex-wrap items-center gap-x-3 gap-y-2 border-b border-border/70 bg-background/95 px-4 py-2.5 backdrop-blur-md md:px-8">
          <SidebarTrigger className="-ml-1" />
          <Separator orientation="vertical" className="hidden data-[orientation=vertical]:h-4 sm:block" />
          <div className="flex min-w-0 flex-1 items-center gap-2 font-mono text-[10px] text-muted-foreground">
            <span>Station</span>
            <span aria-hidden className="text-border">
              /
            </span>
            <span>{group}</span>
            <span aria-hidden className="text-border">
              /
            </span>
            <strong className="truncate font-medium text-foreground">{title}</strong>
          </div>
          <div className="ml-auto flex max-w-full items-center gap-2 [&>span]:hidden sm:[&>span]:inline-flex">
            {actions}
          </div>
          <ThemeToggle />
        </header>
        <div
          id="main-content"
          tabIndex={-1}
          className="mx-auto flex w-full max-w-[90rem] min-w-0 scroll-mt-24 flex-none flex-col gap-7 p-4 pb-12 md:p-8 md:pb-16"
        >
          <section className="flex flex-col gap-3 pt-1 pb-2" aria-labelledby="page-title">
            <div className="flex items-center gap-2.5 font-mono text-[9px] font-medium tracking-[0.13em] text-muted-foreground uppercase">
              <span className="h-0.5 w-5 bg-foreground" aria-hidden />
              Control plane
            </div>
            <div>
              <h1
                id="page-title"
                className="max-w-[20ch] text-[clamp(2.25rem,3.4vw,3rem)] leading-[1.03] font-semibold tracking-[-0.057em] text-balance"
              >
                {title}
              </h1>
              {description && <p className="mt-3 max-w-[62ch] text-sm leading-6 text-muted-foreground">{description}</p>}
            </div>
          </section>
          {children}
        </div>
      </SidebarInset>
    </SidebarProvider>
  )
}

// ---------- states ----------

export function Loading() {
  return (
    <div className="flex flex-col gap-3 px-5 py-4">
      <Skeleton className="h-4 w-36" />
      <Skeleton className="h-3.5 w-64 max-w-full" />
      <div className="mt-1 flex flex-col gap-2">
        <Skeleton className="h-8 w-full" />
        <Skeleton className="h-8 w-full" />
        <Skeleton className="h-8 w-2/3" />
      </div>
    </div>
  )
}

export function ErrorFlash({ message, title = "Request failed" }: { message: string; title?: string }) {
  return (
    <Alert tone="danger" title={title}>
      {message}
    </Alert>
  )
}

export function EmptyState({
  title,
  description,
  action,
  compact,
  className,
}: {
  title: string
  description?: string
  action?: ReactNode
  compact?: boolean
  className?: string
}) {
  return (
    <div
      className={cn(
        compact
          ? "flex flex-col items-center justify-center gap-1 px-4 py-8 text-center"
          : "flex flex-col items-center justify-center gap-1.5 px-6 py-14 text-center",
        className,
      )}
    >
      <p className="text-sm font-medium">{title}</p>
      {description && <p className="max-w-sm text-sm leading-relaxed text-muted-foreground">{description}</p>}
      {action ? <div className="mt-3">{action}</div> : null}
    </div>
  )
}
