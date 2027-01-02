import { Outlet, createFileRoute, useLocation, useMatches, useNavigate } from "@tanstack/react-router"
import { useEffect, useRef } from "react"
import { Loading } from "@/components/shell"
import { useSession, DeviceSession, devicePage } from "@/session"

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
    const { state, observer, dj } = useSession()
    const nav = useNavigate()
    const path = useLocation({ select: (s) => s.href })
    const lastGood = useRef(path)
    if (state === "signed-in") lastGood.current = path

    const destination = dj ? "/console/dj" : "/console/network"
    // The URL can change before the old outlet unmounts during a redirect.
    const renderedPath = useMatches({ select: (matches) => matches.at(-1)?.pathname })
    const restricted = (observer || dj) && renderedPath !== destination
    useEffect(() => {
      if (state === "anonymous") void nav({ to: "/login", search: { next: lastGood.current } })
      else if (restricted) void nav({ to: destination, replace: true })
    }, [state, nav, restricted, destination])

    if (state !== "signed-in" || restricted) return <Loading />
    const hash = path.split("#")[1] ?? ""
    const programmable = devicePage(renderedPath ?? "")
    const device = programmable && hash.startsWith("device-") ? hash.slice(7) : ""
    if (programmable && hash.startsWith("device") && !/^[1-9][0-9]{0,14}$/.test(device))
      return <p role="alert">Invalid device link. Open Fleet to select a device.</p>
    return (
      <DeviceSession key={device + (programmable ? renderedPath : "")} device={device}>
        <Outlet />
      </DeviceSession>
    )
  },
})
