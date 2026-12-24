/** A playlist's rules, shown beside the fields before anything is sent. */

import type { Playlist, Selector } from "./types"

export const NAME_RE = /^[a-z0-9-]{1,32}$/

export const SELECTOR_TYPES: { type: Selector["type"]; label: string; needs: "value" | "path" | "search" }[] = [
  { type: "genre", label: "Genre", needs: "value" },
  { type: "artist", label: "Artist", needs: "value" },
  { type: "album", label: "Album", needs: "value" },
  { type: "folder", label: "Folder", needs: "path" },
  { type: "track", label: "Track", needs: "search" },
]

export type Draft = { name: string; order: Playlist["order"]; entries: Selector[] }

/** The rules a draft breaks, in the order a person meets them on the form. */
export function validate(d: Draft): string[] {
  const problems: string[] = []
  if (!NAME_RE.test(d.name)) {
    problems.push("The name is the mount: lowercase letters, digits and dashes, 1 to 32 of them.")
  }
  if (d.entries.some((e) => !e.value.trim())) {
    problems.push("Every selector needs a value.")
  }
  return problems
}
