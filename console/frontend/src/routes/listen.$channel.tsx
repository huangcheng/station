import { createFileRoute } from "@tanstack/react-router"
import { RadioPlayer } from "@/radio/player"

export const Route = createFileRoute("/listen/$channel")({
  component: function Listen() {
    return <RadioPlayer initialMount={"/" + Route.useParams().channel} />
  },
})
