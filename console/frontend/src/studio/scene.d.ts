import type { Playlist } from "@/lib/types"

export type SceneChannel = Pick<Playlist, "mount" | "name" | "status"> & {
  now: { title: string } | null
  listeners: number | null
  artwork?: string
  source?: string | null
  regions?: string[]
}

export interface StudioScene {
  updateBroadcast(channel: SceneChannel | null): void
  setPaused(paused: boolean): void
  focusDesk(): void
  resetCamera(): void
  changeLighting(mode: string): void
  setRoom(room: string): void
  dispose(): void
}

export function createStudio(
  container: HTMLElement,
  actions: {
    listen(): void
    next(): void
    level(channel: number): number
    phase(phase: string): void
    locationUnavailable(): void
    unavailable(): void
  },
): StudioScene
