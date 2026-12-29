import type { Playlist } from "@/lib/types"

export interface StudioScene {
  updateBroadcast(channel: Playlist | null): void
  setPaused(paused: boolean): void
  focusDesk(): void
  resetCamera(): void
  changeLighting(mode: string): void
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
