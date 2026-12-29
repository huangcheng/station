import { createFileRoute, redirect } from "@tanstack/react-router"
import { RadioPlayer } from "@/radio/player"

export const Route = createFileRoute("/")({
  beforeLoad({ location }) {
    if (location.hash === "status" || location.hash === "studio") {
      throw redirect({ to: "/console", hash: location.hash, replace: true })
    }
  },
  component: RadioPlayer,
})
