/** Calls to the console's service. The browser talks only to it. */

export class ApiError extends Error {
  status: number
  code: string
  constructor(status: number, code: string, message: string) {
    super(message)
    this.status = status
    this.code = code
  }
}

/** The session is gone: the next request must sign in again. */
export class SessionLost extends Error {
  constructor() {
    super("session lost")
    this.name = "SessionLost"
  }
}

async function call<T>(method: string, path: string, body?: unknown): Promise<T> {
  const init: RequestInit = { method, credentials: "same-origin", headers: {} }
  if (body !== undefined) {
    init.headers = { "Content-Type": "application/json" }
    init.body = JSON.stringify(body)
  }
  const r = await fetch(path, init)
  if (r.status === 401) throw new SessionLost()
  if (!r.ok) {
    let code = "error"
    let message = `the console answered ${r.status}`
    try {
      const j = await r.json()
      code = j.error ?? code
      if (Array.isArray(j.detail)) {
        message = j.detail
          .map((d: { loc?: string[]; msg: string }) =>
            [d.loc?.slice(1).join("."), d.msg].filter(Boolean).join(" · "),
          )
          .join(". ")
      } else message = j.message ?? j.detail ?? message
    } catch {}
    throw new ApiError(r.status, code, message)
  }
  if (r.status === 204) return undefined as T
  return (await r.json()) as T
}

export const api = {
  get: <T>(path: string) => call<T>("GET", path),
  post: <T>(path: string, body?: unknown) => call<T>("POST", path, body),
  put: <T>(path: string, body?: unknown) => call<T>("PUT", path, body),
  delete: <T>(path: string, body?: unknown) => call<T>("DELETE", path, body),
}
