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
  const { login, state, observer } = useSession()
  const nav = useNavigate()
  // strict: false reads the current location, so an optional ?next= needs
  // no matched route to be looked up by name
  const { next } = useSearch({ strict: false }) as { next?: string }
  const [username, setUsername] = useState("")
  const [code, setCode] = useState("")
  const [password, setPassword] = useState("")
  const [refused, setRefused] = useState(false)
  const [unreachable, setUnreachable] = useState(false)
  const { theme, toggle } = useTheme()

  // Already signed in and visiting /login: go on in. Its own effect, so
  // it does not race the navigation a successful submit makes.
  useEffect(() => {
    if (state !== "signed-in" || refused) return
    const [path, hash] = (next ?? "/console").split("#")
    const target =
      /^\/(console(\/(network|programming|dj))?|library|logs|maintenance|playlists(\/[a-z0-9-]+)?)$/.test(
        path,
      )
        ? path
        : "/console"
    void nav({ to: observer ? "/console/network" : target, hash: hash === "status" ? hash : undefined })
  }, [state, refused, next, nav, observer])

  const submit = async (e: FormEvent) => {
    e.preventDefault()
    setRefused(false)
    setUnreachable(false)
    try {
      const ok = await login(username, password, code)
      if (!ok) setRefused(true)
    } catch {
      setUnreachable(true)
    }
  }

  return (
    <main className="grid min-h-svh lg:grid-cols-[1.1fr_1fr]">
      <section className="studio-cover relative hidden flex-col justify-between overflow-hidden bg-sidebar p-10 text-sidebar-foreground lg:flex">
        <div className="flex items-center gap-3">
          <span className="grid size-11 place-items-center rounded-[14px] bg-sidebar-primary text-sidebar-primary-foreground ring-1 ring-sidebar-border">
            <Radio className="size-5" aria-hidden />
          </span>
          <div className="flex flex-col gap-1">
            <span className="text-[21px] leading-none font-semibold tracking-[-0.045em]">Station</span>
            <span className="font-mono text-xs tracking-[0.12em] text-sidebar-foreground/55 uppercase">
              console
            </span>
          </div>
        </div>
        <div>
          <div className="dial" aria-hidden />
          <h1 className="mt-8 font-serif text-6xl tracking-tight">Station FM</h1>
          <p className="mt-3 text-sidebar-foreground/80">Broadcast studio &amp; channel management</p>
        </div>
        <span className="text-xs uppercase tracking-widest text-sidebar-foreground/75">Operator access</span>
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
        <form
          onSubmit={submit}
          className="mx-auto flex w-full max-w-sm flex-col gap-5 rounded-2xl border bg-card p-6 shadow-sm"
        >
          <div className="flex flex-col gap-1.5">
            <h2 className="text-2xl font-semibold tracking-[-0.04em]">Sign in</h2>
            <p className="text-sm text-muted-foreground">Use your station operator credentials.</p>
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
          <div className="flex flex-col gap-2">
            <Label htmlFor="code">Authenticator code (if enabled)</Label>
            <Input
              id="code"
              inputMode="numeric"
              autoComplete="one-time-code"
              maxLength={6}
              value={code}
              onChange={(e) => setCode(e.target.value)}
            />
          </div>
          {refused && (
            <p role="alert" className="text-sm text-destructive">
              Check your name, password and authenticator code.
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
