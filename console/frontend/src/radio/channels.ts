import type { SceneChannel } from "@/studio/scene"

export function channelsFromStatus(value: unknown): SceneChannel[] {
  const stats = (value as { icestats?: { source?: unknown } } | null)?.icestats
  if (!stats || stats.source === undefined) throw new Error("Invalid station response")
  const sources = Array.isArray(stats.source) ? stats.source : [stats.source]
  const channels: SceneChannel[] = []
  for (const source of sources) {
    if (!source) continue
    const { mount, listeners, title } = source
    // Use the public mount path only. The advertised listen URL may be internal.
    if (
      typeof mount !== "string" ||
      !/^\/[\w.-]+(?:\/[\w.-]+)*$/.test(mount) ||
      mount.split("/").some((part) => part === "." || part === "..")
    )
      continue
    channels.push({
      mount,
      name: mount.slice(1),
      status: "playing",
      listeners: Number.isSafeInteger(listeners) && listeners >= 0 ? listeners : null,
      now: typeof title === "string" && title.trim() ? { title } : null,
    })
  }
  return channels
}
