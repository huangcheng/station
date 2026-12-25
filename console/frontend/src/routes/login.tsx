import { useEffect, useState, type FormEvent } from "react"
import { createFileRoute, useNavigate, useSearch } from "@tanstack/react-router"
import { Radio, Moon, Sun } from "lucide-react"
import { Button } from "@/components/ui/button"
import { Input } from "@/components/ui/input"
import { Label } from "@/components/ui/label"
import { useSession } from "@/session"
import { cn } from "@/lib/utils"
import { ThemeProvider, useTheme } from "@/components/shell"

function Search(search: Record<string, unknown>): { next?: string } {
  const next = search.next
  return { next: typeof next === "string" ? next : undefined }
}

export const Route = createFileRoute("/login")({
  validateSearch: Search,
  component: () => (
    <ThemeProvider>
      <LoginPage />
    </ThemeProvider>
  ),
})

/** Sign-in, in janus's split composition: a deep-ink brand panel beside
 * a short working form. One field: the admin password. */
export function LoginPage() {
  const { login, state } = useSession()
  const nav = useNavigate()
  // strict: false reads the current location, so an optional ?next= needs
  // no matched route to be looked up by name
  const { next } = useSearch({ strict: false }) as { next?: string }
  const [username, setUsername] = useState("")
  const [password, setPassword] = useState("")
  const [refused, setRefused] = useState(false)
  const [unreachable, setUnreachable] = useState(false)
  const { theme, toggle } = useTheme()

  // Already signed in and visiting /login: go on in. Its own effect, so
  // it does not race the navigation a successful submit makes.
  useEffect(() => {
    if (state === "signed-in" && !refused) void nav({ to: next ?? "/" })
  }, [state, refused, next, nav])

  const submit = async (e: FormEvent) => {
    e.preventDefault()
    setRefused(false)
    setUnreachable(false)
    try {
      const ok = await login(username, password)
      if (ok) void nav({ to: next ?? "/" })
      else setRefused(true)
    } catch {
      setUnreachable(true)
    }
  }

  return (
    <main className="grid min-h-svh lg:grid-cols-[1.1fr_1fr]">
      <section className="relative hidden flex-col justify-between overflow-hidden bg-sidebar p-10 text-sidebar-foreground lg:flex">
        <div className="flex items-center gap-3">
          <span className="grid size-11 place-items-center rounded-[14px] bg-sidebar-primary text-sidebar-primary-foreground ring-1 ring-sidebar-border">
            <Radio className="size-5" aria-hidden />
          </span>
          <div className="flex flex-col gap-1">
            <span className="text-[21px] leading-none font-semibold tracking-[-0.045em]">Station</span>
            <span className="font-mono text-[9px] tracking-[0.12em] text-sidebar-foreground/55 uppercase">console</span>
          </div>
        </div>
        <div>
          <h1 className="max-w-[16ch] text-[clamp(2.25rem,3.4vw,3rem)] leading-[1.03] font-semibold tracking-[-0.057em] text-balance">
            What is on air, and what plays next.
          </h1>
          <p className="mt-4 max-w-[46ch] text-sm leading-6 text-sidebar-foreground/70">
            The station&apos;s playlists, its library and its log, from one place. The console asks the
            station; the station does the work.
          </p>
        </div>
        <p className="font-mono text-[9px] tracking-[0.13em] text-sidebar-foreground/45 uppercase">Control plane</p>
      </section>

      <section className="flex flex-col justify-center gap-6 p-6 sm:p-10">
        <div className="flex items-center justify-between lg:justify-end">
          <div className="flex items-center gap-3 lg:hidden">
            <span className="grid size-9 place-items-center rounded-[12px] bg-sidebar-primary text-sidebar-primary-foreground">
              <Radio className="size-4" aria-hidden />
            </span>
            <span className="text-lg font-semibold tracking-[-0.04em]">Station</span>
          </div>
          <Button variant="ghost" size="icon" onClick={toggle} aria-label="Toggle theme">
            {theme === "light" ? <Moon className="size-4" /> : <Sun className="size-4" />}
          </Button>
        </div>
        <form onSubmit={submit} className="mx-auto flex w-full max-w-sm flex-col gap-5">
          <div className="flex flex-col gap-1.5">
            <h2 className="text-2xl font-semibold tracking-[-0.04em]">Sign in</h2>
            <p className="text-sm text-muted-foreground">With the station&apos;s admin password.</p>
          </div>
          <div className="flex flex-col gap-2">
            <Label htmlFor="username">Username</Label>
            <Input
              id="username"
              name="username"
              type="text"
              autoComplete="username"
              value={username}
              onChange={(e) => setUsername(e.target.value)}
              autoFocus
            />
          </div>
          <div className="flex flex-col gap-2">
            <Label htmlFor="password">Password</Label>
            <Input
              id="password"
              name="password"
              type="password"
              autoComplete="current-password"
              value={password}
              onChange={(e) => setPassword(e.target.value)}
            />
          </div>
          {refused && (
            <p role="alert" className="text-sm text-destructive">
              The name or the password is wrong.
            </p>
          )}
          {unreachable && (
            <p role="alert" className="text-sm text-destructive">
              The station cannot be reached.
            </p>
          )}
          <Button type="submit" className={cn("w-full")} disabled={!username || !password}>
            Sign in
          </Button>
        </form>
      </section>
    </main>
  )
}
