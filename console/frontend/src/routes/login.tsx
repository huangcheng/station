import { useEffect, useState, type FormEvent } from "react"
import { createFileRoute, useNavigate, useSearch } from "@tanstack/react-router"
import { BrandMark } from "@/components/navigation"
import { Button } from "@/components/ui/button"
import { Input } from "@/components/ui/input"
import { Label } from "@/components/ui/label"
import { useSession } from "@/session"
import { ThemeProvider, ThemeToggle } from "@/components/shell"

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

  // Already signed in and visiting /login: go on in. Its own effect, so
  // it does not race the navigation a successful submit makes.
  useEffect(() => {
    if (state !== "signed-in" || refused) return
    const [path, hash] = (next ?? "/console").split("#")
    const target =
      /^\/(console(\/(network|cluster|programming|routing|fleet|operations|dj))?|library|logs|maintenance|playlists(\/[a-z0-9-]+)?)$/.test(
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
    <main className="station-console grid min-h-svh place-items-center px-5 py-10">
      <title>Sign in · Station Console</title>
      <section className="w-full max-w-[410px] overflow-hidden rounded-xl border bg-card">
        <header className="relative flex h-28 items-center justify-between overflow-hidden bg-sidebar px-6 text-sidebar-foreground">
          <svg
            aria-hidden="true"
            viewBox="0 0 210 112"
            className="absolute right-0 h-full max-w-[33%]"
            preserveAspectRatio="xMinYMid slice"
          >
            {Array.from({ length: 16 }, (_, i) => (
              <circle
                key={i}
                cx="153"
                cy="55"
                r={10 + i * 8}
                fill="none"
                stroke={i === 7 ? "#ff985f" : "#506560"}
                strokeWidth={i === 7 ? 3 : 1}
              />
            ))}
          </svg>
          <BrandMark />
          <div className="relative rounded-lg bg-sidebar hover:text-foreground">
            <ThemeToggle />
          </div>
        </header>
        <form onSubmit={submit} className="flex flex-col gap-5 p-6 sm:p-8">
          <h1 className="text-2xl font-semibold tracking-tight">Sign in</h1>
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
          <Button type="submit" className="h-11 w-full" disabled={!username || !password}>
            Sign in
          </Button>
        </form>
      </section>
    </main>
  )
}
