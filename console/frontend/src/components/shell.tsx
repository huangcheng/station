import { createContext, useCallback, useEffect, useContext, useMemo, useState, type ReactNode } from "react"
import { Moon, Sun } from "lucide-react"
import { AppSidebar, PageFinder, type NavGroup } from "@/components/navigation"
import { cn } from "@/lib/utils"
import { Button } from "@/components/ui/button"
import { Skeleton } from "@/components/ui/skeleton"
import { Alert } from "@/components/ui/alert"
import { SidebarInset, SidebarProvider, SidebarTrigger } from "@/components/ui/sidebar"

// ---------- theme ----------

type Theme = "light" | "dark"

const THEME_COLORS: Record<Theme, string> = {
  light: "#f6f3ed",
  dark: "#0c191a",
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

// ---------- the page frame ----------

const clockFormat = new Intl.DateTimeFormat("en-GB", { timeStyle: "medium", hourCycle: "h23" })

export function LocalClock() {
  const [now, setNow] = useState(() => new Date())
  useEffect(() => {
    const timer = window.setInterval(() => setNow(new Date()), 1000)
    return () => window.clearInterval(timer)
  }, [])
  return (
    <time
      title={clockFormat.resolvedOptions().timeZone}
      dateTime={now.toISOString()}
      className="flex items-center gap-2 font-mono text-sm"
    >
      <span className="hidden text-[10px] tracking-wider text-muted-foreground uppercase sm:inline">
        Local
      </span>
      {clockFormat.format(now)}
    </time>
  )
}

export function Metrics({ items }: { items: [string, ReactNode][] }) {
  return (
    <dl className="console-metrics">
      {items.map(([label, value]) => (
        <div key={label}>
          <dt>{label}</dt>
          <dd>{value}</dd>
        </div>
      ))}
    </dl>
  )
}

export function Layout({
  children,
  title,
  actions,
  group,
}: {
  children: ReactNode
  title: string
  actions?: ReactNode
  group: NavGroup
}) {
  return (
    <SidebarProvider className="station-console">
      <title>{title + " · Station Console"}</title>
      <a
        href="#main-content"
        onClick={(event) => {
          // The Status route shares /console with the studio and uses the hash.
          event.preventDefault()
          const content = document.getElementById("main-content")
          content?.focus()
          content?.scrollIntoView()
        }}
        className="sr-only focus:not-sr-only focus:fixed focus:top-3 focus:left-3 focus:z-50 focus:rounded-md focus:bg-primary focus:px-4 focus:py-2 focus:text-sm focus:font-medium focus:text-primary-foreground"
      >
        Skip to content
      </a>
      <AppSidebar />
      <SidebarInset>
        <header className="sticky top-0 z-20 flex min-h-14 shrink-0 items-center gap-2 border-b bg-card px-4 sm:gap-4 md:px-8">
          <SidebarTrigger className="-ml-1" />
          <span className="mr-auto border-l pl-3 text-[13px] font-medium text-muted-foreground">{group}</span>
          <PageFinder />
          <LocalClock />
          <ThemeToggle />
        </header>
        <div
          id="main-content"
          tabIndex={-1}
          className="mx-auto flex w-full max-w-[1232px] min-w-0 scroll-mt-20 flex-none flex-col gap-6 px-4 py-6 pb-14 md:px-8 md:pt-8 xl:px-10"
        >
          <section className="flex flex-wrap items-center justify-between gap-3" aria-labelledby="page-title">
            <div className="min-w-0">
              <h1
                id="page-title"
                className="text-[28px] leading-tight font-semibold tracking-[-.04em] sm:text-[32px]"
              >
                {title}
              </h1>
            </div>
            {actions && <div className="flex max-w-full flex-wrap items-center gap-2">{actions}</div>}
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
