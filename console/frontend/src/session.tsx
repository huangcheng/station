import { createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode } from "react"
import { api, SessionLost } from "./api"

export type SessionState = "loading" | "anonymous" | "signed-in"

type SessionValue = {
  device?: string
  observer: boolean
  dj: boolean
  state: SessionState
  /** Prove the name and the password to the console; true when they
   * were accepted. */
  login: (username: string, password: string, code?: string) => Promise<boolean>
  logout: () => Promise<void>
  /** The API calls, bound to the session: a lost session flips it. */
  get: <T>(path: string) => Promise<T>
  post: <T>(path: string, body?: unknown) => Promise<T>
  put: <T>(path: string, body?: unknown) => Promise<T>
  del: <T>(path: string, body?: unknown) => Promise<T>
}

const Ctx = createContext<SessionValue | null>(null)

export function SessionProvider({ children }: { children: ReactNode }) {
  const [dj, setDJ] = useState(false)
  const [observer, setObserver] = useState(false)
  const [state, setState] = useState<SessionState>("loading")
  const set = useCallback((s: SessionState) => setState(s), [])

  const identify = useCallback(
    () =>
      api.get<{ authenticated: boolean; role?: string }>("/api/session").then(({ role }) => {
        setDJ(role === "dj")
        setObserver(role === "observer")
        set("signed-in")
      }),
    [set],
  )

  useEffect(() => {
    identify().catch(() => set("anonymous"))
  }, [identify])

  const lose = useCallback(
    (e: unknown) => {
      if (e instanceof SessionLost) set("anonymous")
      throw e
    },
    [set],
  )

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
      observer,
      dj,
      async login(username, password, code) {
        try {
          await api.post("/api/login", { username, password, code: code || undefined })
          await identify()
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
    [state, bound, observer, dj, identify],
  )

  return <Ctx.Provider value={value}>{children}</Ctx.Provider>
}

export function useSession(): SessionValue {
  const v = useContext(Ctx)
  if (!v) throw new Error("useSession must be used inside <SessionProvider>")
  return v
}

export function devicePage(path: string) {
  return /^\/(playlists(\/.*)?|library|console\/programming)$/.test(path)
}

export function DeviceSession({ device, children }: { device: string; children: ReactNode }) {
  const parent = useSession()
  const scoped = useMemo<SessionValue>(() => {
    if (!device) return parent
    const url = (path: string) =>
      /^\/api\/(library|playlists|schedule)(\/|\?|$)/.test(path)
        ? "/api/devices/" + device + path.slice(4)
        : path
    return {
      ...parent,
      device,
      get: (path) => parent.get(url(path)),
      post: (path, body) => parent.post(url(path), body),
      put: (path, body) => parent.put(url(path), body),
      del: (path, body) => parent.del(url(path), body),
    }
  }, [parent, device])
  return <Ctx.Provider value={scoped}>{children}</Ctx.Provider>
}

export function useDeviceHash() {
  const { device } = useSession()
  return (path: string) => (device && devicePage(path) ? "device-" + device : undefined)
}
