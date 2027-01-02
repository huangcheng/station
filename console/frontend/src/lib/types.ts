/** What the station's API answers, as the console reads it. */

export type SelectorType = "artist" | "album" | "genre" | "folder" | "track"

export interface Selector {
  type: SelectorType
  value: string
}

export interface NowPlaying {
  ref: string
  title: string
  artist: string | null
  since_ms: number
}

export type PlaylistStatus = "playing" | "stopped" | "empty"

export interface Playlist {
  revision?: string
  name: string
  mount: string
  order: "sorted" | "shuffle"
  entries: Selector[]
  tracks: number
  status: PlaylistStatus
  listeners: number
  now: NowPlaying | null
}

export interface Track {
  ref: string
  title: string | null
  artist: string | null
  album: string | null
  genre: string | null
  track_no: number | null
}

export interface Problem {
  ref: string
  reason: string
  at: number
}

export interface LogLine {
  text: string
  level: string
  at: string
}

export interface TrashedFile {
  id: string
  ref: string
  at: number
}

export interface AuditRow {
  at: number
  action: string
  target: string
  detail: string | null
}
