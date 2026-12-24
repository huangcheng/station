# Playlists Design

## Problem

`playout` streams one music directory on one mount. A listener who wants a
different stream has no way to get one, and an operator has no way to
define one. Icecast 2.4.4 has no playlist concept at all — the word does
not appear in its source — and a query string on a listener URL is not part
of the mount name, so `/stream?playlist=…` can never select audio. What
plays is decided entirely by the source client.

A playlist is a **curation** over a library, and curation is many-to-many
with storage: one playlist spans folders, and one track belongs to several
playlists (an album is both "Genshin" and "OST"). A folder therefore cannot
*be* a playlist; a playlist must be its own artefact that references the
library by selector, and the library's folders may live anywhere
(`/foo/xxx`, `/bar/xxx`).

## Decisions

- **One mount per playlist.** Each playlist is a real Icecast mount with its
  own `playout` instance. This is what Icecast operators do today, needs no
  protocol surface, and gets cluster replication, cross-node fallback,
  `/admin/stats` and the YP listing for free. A query-selected single mount
  is rejected: no Icecast does it, and it would require a listener hook the
  core does not have.
- **The core stays untouched.** `apps/ice` has hooks only for mount,
  stats and config events — none for an extra HTTP path. So the playlist
  API is **not** on the Icecast port. It lives in `ice_ext` on its own
  port, reached through the reverse proxy on its own hostname. The
  dashboard is an HTTP client of that API and nothing else.
- **Each component keeps its own stack.** Erlang keeps `{deps, []}` and
  uses OTP's Mnesia. The dashboard may use FastAPI, React and its own
  Postgres for its own concerns (users, analytics). Neither side can leak
  into the other because the contract is HTTP.
- **Mnesia is the truth for what plays.** A playlist write *is* the effect:
  there is no polling window between "saved" and "applied". Only curated
  data (playlists, entries) is persisted and migrated. The track index is
  derived from the scan, RAM-only, and rebuilt rather than migrated.
- **Migrations are supplied by the project.** Mnesia has the primitives
  (`create_table`, `add_table_index`, `transform_table`) but no version or
  runner. `playout_schema` keeps one version row and an ordered list of
  upgrade functions, applied at boot; a failed migration refuses to start.
- **Tags select, so they are indexed.** `playout_audio:title/1` already runs
  one ffprobe per track at scan time; it is widened to keep artist, album,
  genre and track number too. Genre is normalised (case-folded, trimmed)
  and the API offers the values that exist, never free text.
- **Order.** Entries play in playlist order. Within an entry, tracks sort by
  `album, track_no`, so albums stay whole. A playlist has one `order`
  setting, `sorted` or `shuffle` (whole albums shuffled, never split), and
  loops forever.

## Config (station-only, parsed by the extension, as `<cluster>` is)

```xml
<playlists>
  <port>9100</port>                    <!-- the API's own port -->
  <dir>/var/lib/station/playlists</dir> <!-- Mnesia dir -->
  <library>
    <root>/foo/xxx</root>
    <root>/bar/xxx</root>
  </library>
</playlists>
```

`PLAYOUT_DIR` remains for a single-mount node without `<playlists>`.

## Data model

- `playlist` — `{name, mount, order, entries, updated_at}`; `name` is the
  key and is `[a-z0-9-]{1,32}`; `mount` is `"/" ++ name`.
- `playlist_entry` — ordered selectors belonging to a playlist:
  `{type :: artist | album | genre | folder | track, value}`.
- `track` (RAM, derived) — `{ref, title, artist, album, genre, track_no,
  kind}`; `ref` is the `playout` track ref (file path or zip member).

## API (Bearer = the existing `admin-password`; JSON in and out)

| Method | Path | Body / result |
|---|---|---|
| `GET` | `/playlists` | `[{name, mount, order, entries, now}]` |
| `POST` | `/playlists` | `{name, order?, entries}` → `201` + playlist; `409` if the name exists |
| `GET` | `/playlists/<name>` | the playlist with its resolved track count |
| `PUT` | `/playlists/<name>` | full replace of `order` and `entries` |
| `DELETE` | `/playlists/<name>` | `204`; the mount goes away |
| `GET` | `/library/artists` · `/albums` · `/genres` | the distinct values that exist |
| `GET` | `/library/tracks?q=` | tracks whose title/artist/album contains `q` (for the track picker) |

Every error is `{"error": "<code>", "message": "<text>"}` with a 4xx status.
