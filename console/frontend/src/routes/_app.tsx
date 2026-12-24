import { Outlet, createFileRoute, useLocation, useNavigate } from "@tanstack/react-router"
import { useEffect, useRef } from "react"
import { Loading } from "@/components/shell"
import { useSession } from "@/session"

/** Every page lives under this route. A session that is gone sends the
 * operator to sign-in and remembers where they were, so signing in
 * again brings them back.
 *
 * The session is learned by a provider above the router, after the
 * first render, so the guard watches it and navigates from an effect:
 * a redirect thrown from beforeLoad would run before the session is
 * known, and one thrown from a component is only a render error. The
 * page to return to is the one showing while the session was still
 * good: it is remembered on every render in that state, since by the
 * time the effect runs the router may already be moving elsewhere. */
export const Route = createFileRoute("/_app")({
  component: () => {
    const { state } = useSession()
    const nav = useNavigate()
    const path = useLocation({ select: (s) => s.pathname })
    const lastGood = useRef(path)
    if (state === "signed-in") lastGood.current = path

    useEffect(() => {
      if (state === "anonymous") void nav({ to: "/login", search: { next: lastGood.current } })
    }, [state, nav])

    if (state !== "signed-in") return <Loading />
    return <Outlet />
  },
})
