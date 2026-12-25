import { createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode } from "react"
import { api, SessionLost } from "./api"

export type SessionState = "loading" | "anonymous" | "signed-in"

type SessionValue = {
  state: SessionState
  /** Prove the name and the password to the console; true when they
   * were accepted. */
  login: (username: string, password: string) => Promise<boolean>
  logout: () => Promise<void>
  /** The API calls, bound to the session: a lost session flips it. */
  get: <T>(path: string) => Promise<T>
  post: <T>(path: string, body?: unknown) => Promise<T>
  put: <T>(path: string, body?: unknown) => Promise<T>
  del: <T>(path: string, body?: unknown) => Promise<T>
}

const Ctx = createContext<SessionValue | null>(null)

export function SessionProvider({ children }: { children: ReactNode }) {
  const [state, setState] = useState<SessionState>("loading")
  const set = useCallback((s: SessionState) => setState(s), [])

  useEffect(() => {
    api
      .get<{ authenticated: boolean }>("/api/session")
      .then(() => set("signed-in"))
      .catch(() => set("anonymous"))
  }, [set])

  const lose = useCallback((e: unknown) => {
    if (e instanceof SessionLost) set("anonymous")
    throw e
  }, [set])

  const bound = useMemo(() => {
    const wrap =
      <A extends unknown[], R>(f: (...a: A) => Promise<R>) =>
      async (...a: A) =>
        f(...a).catch(lose)
    return { get: wrap(api.get), post: wrap(api.post), put: wrap(api.put), del: wrap(api.delete) }
  }, [lose])

  const value = useMemo<SessionValue>(
    () => ({
      state,
      async login(username, password) {
        try {
          await api.post("/api/login", { username, password })
          set("signed-in")
          return true
        } catch {
          return false
        }
      },
      async logout() {
        await api.post("/api/logout")
        set("anonymous")
      },
      ...bound,
    }),
    [state, bound],
  )

  return <Ctx.Provider value={value}>{children}</Ctx.Provider>
}

export function useSession(): SessionValue {
  const v = useContext(Ctx)
  if (!v) throw new Error("useSession must be used inside <SessionProvider>")
  return v
}
