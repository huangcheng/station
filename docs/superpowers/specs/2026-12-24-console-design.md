# Station dashboard — design

**Date:** 2026-12-24
**Status:** draft, awaiting review

## Intent

The station is run today with `curl` and a shell. Playlists are created by
hand-writing JSON against the admin password; folders are added by editing
`icecast.xml` and restarting; a file that will not decode is found by reading
the log. This design adds a **console**: a web application an operator signs
into, to see what is on air and to change it.

It is wanted for three reasons, in the owner's words:

1. **Manage playlists.** Create, edit, reorder and delete them by picking
   from the library, instead of by writing selectors as JSON.
2. **Mount or unmount folders, delete files, do maintenance.** The library
   becomes something operated live, not something configured at boot.
3. **OpenTelemetry.** Every action the console takes should be a trace that
   can be read afterwards: who asked for what, what the station did with it,
   how long it took. A static page cannot offer that; a service can.

Success is: the owner runs the station for a week without opening a shell
for anything in 1 or 2, and can answer "what happened when I deleted that
file" from a trace.

## What the owner decided

These were asked and answered, and are not open:

| Question | Decision |
|---|---|
| Backend | Python, FastAPI |
| Frontend | React |
| Visual design | Taken from `~/Projects/janus/dashboard` (`DESIGN.md`), wholesale |
| Where the code lives | In this repository, as its own directory; **not** mixed into `apps/ice` |
| Who deletes files | The station, through a maintenance API; never the dashboard service |
| A file deleted while playing | Stop it at once and pick the next track |
| Tracing backend | This work sets one up (none exists today) |
| Maintenance scope | Deleting files, **and logs** |
| Deletion safety | A trash directory with a grace window, plus confirmation and an audit trail |

## Goals, non-goals, anti-goals

**Goals**

- See what is on air: every playlist's mount, its current track, its
  listeners, live.
- Manage playlists end to end from the browser, backed by the existing API.
- Mount and unmount library folders live, without a restart or a config edit.
- Delete a library file safely: confirm, move to trash, audit, and have the
  station stop playing it and move on.
- Read and filter the station's log.
- Trace every request the console handles and every call it makes.

**Non-goals**

- Public pages. The console is for operators; listeners keep using their
  players.
- Scheduling, programmes, or anything time-based.
- Editing tags, renaming, or moving files. (Named as possible later work.)
- User accounts. One credential: the station's admin password.
- Multiple stations from one console.

**Anti-goals — would make this a failure even if it worked**

- **The console touches music files directly.** The station owns the
  library; a second writer is the one-owner rule broken.
- **The Icecast wire changes.** Nothing here may alter what a client that
  works against real Icecast sees. `apps/ice` gains no route and no hook for
  the console.
- **A deletion that cannot be undone or traced.** No removal without the
  trash window and an audit row.
- **The console becomes required.** The station must run exactly as today
  with the console switched off.

## Constraints

- `{deps, []}` applies to Erlang and is untouched. The console's Python and
  Node dependencies live in its own directory with their own lockfiles.
- `apps/ice` obeys Icecast 2.4.4 and is **not modified** by this design. The
  console's server side is `ice_ext`, on its own port, exactly as the
  playlists API is.
- `playout` and `ice_ext` still never call each other. New behaviour crosses
  that line by message only.
- The console is an HTTP client of the station's API and nothing else, as
  the playlists design already rules.
- Every Erlang task still ends with `rebar3 eunit` and `rebar3 xref` green.
- Production runs in Docker with a read-only root filesystem: anything the
  console or station writes needs a volume.

## Approaches considered

### Where the console's logic runs

- **Static page in the station's webroot, calling the API directly.**
  Smallest thing; no trace of anything, because no service participates.
  Rejected for the telemetry goal.
- **FastAPI service, server-rendered pages.** Fully traceable, no Node
  toolchain. Rejected because the owner wants React and the janus design.
- **FastAPI service + React single-page app** — **chosen.** The browser calls
  only the service; the service calls the station. Every action is one
  traceable request.

### How the console learns what is on air

- **The service polls the station's API.** Chosen for the first version:
  the API already answers in one call, and a two-second poll is what the log
  page needs anyway.
- **The station pushes updates** (server-sent events over the API). Better
  latency and fewer requests, but a new long-lived route in `ice_ext` and a
  pub/sub the API does not have today. Left for later; the poll is the seam.

### How telemetry is implemented

- **Hand-rolled OTLP/JSON**, as janus does. Janus's reason is a repo rule
  against dependencies; that rule is Erlang's and does not reach here.
- **The OpenTelemetry SDK** (`opentelemetry-sdk`, the OTLP HTTP exporter,
  the FastAPI and `httpx` instrumentations) — **chosen.** Correct W3C
  trace-context propagation and span semantics for a few lines, and the
  FastAPI surface is worth instrumenting here because every operator action
  *is* an HTTP request. This is a deliberate departure from janus.

### Where the code lives

- **Its own repository.** Matches janus's deployables, but splits one HTTP
  contract across two repos.
- **A directory in this repository** — **chosen**, by the owner: "separate"
  means not mixed into the Icecast core. The repo's `apps/` holds OTP
  applications only, so the console sits beside it as `console/`, with its
  own toolchain, lockfiles, Dockerfile and tests. The Erlang commands never
  see it.

## The design

### Layout

```
console/
  backend/            FastAPI: auth, the station client, the JSON API the SPA calls
    app/
      main.py         the app; OpenTelemetry set up here
      auth.py         the session, and the admin password the service holds
      station.py      the one place that calls the station's API (httpx, traced)
      audit.py        who did what, appended to a file the service owns
    pyproject.toml    uv-managed
    tests/
  frontend/           React: Vite, TypeScript, Tailwind v4, Radix/shadcn, TanStack Router
    src/
      routes/         one per page, as janus groups them
      components/     janus's components/ui, taken across
      api.ts
    package.json
  Dockerfile          builds the SPA, then the service; the service serves the SPA
```

### Pages

Navigation follows janus's groups — Overview, Configure, Observe, System —
with the same deep-ink sidebar, chartreuse primary actions, Geist and Geist
Mono, fluid editorial page titles, and `Table flush` for dense lists.

| Group | Page | What it shows | What it does |
|---|---|---|---|
| Overview | **Status** | every playlist: mount, now playing, listeners, state | — |
| Configure | **Playlists** | the list, each with its track count and state | create, edit (pick by artist / album / genre / folder / track; reorder), delete |
| Configure | **Library** | the roots; the tracks under them, searchable | mount a folder, unmount a folder, delete a file |
| Observe | **Now playing** | the current track per mount, updated every few seconds | skip (the playout API's own) |
| Observe | **Logs** | the station's error log, newest first, filterable by text | — |
| System | **Maintenance** | files that failed to decode; recent deletions | delete a file (confirm → trash → audit) |

Loading, empty, error, disabled and stale states are designed compositions,
as janus requires — never a blank card.

### Sign-in

One credential: the station's admin password. The service holds it in its
environment (`STATION_ADMIN_PASSWORD`) and never sends it to the browser.
The sign-in page asks for it, the service verifies it against the station
(`GET /playlists` with the token; a `200` proves it), and sets a signed
session cookie. Every later request carries the cookie; the service adds the
token when it calls the station. The session is an HttpOnly, SameSite=Lax
cookie with a server-side expiry.

### The station API additions

All in `ice_ext`, on the playlists port, behind the same Bearer token.
`apps/ice` is not touched.

**Now playing and listeners** — closes a gap the console would hit on its
first page. `GET /playlists` and `GET /playlists/<name>` gain, per playlist:

- `now`: the current track's title, artist and ref, from the instance's
  queue (`playout_queue:now/1`); `null` when nothing plays.
- `listeners`: the mount's listener count, from the core's stats
  (`ice_stats:get({listeners, Mount})`), which the API reads as `/admin/stats`
  does. The core is read, not changed.
- `status`: `playing` when a source holds the mount, `stopped` when the
  playlist has tracks but no mount, `empty` when it has none.

The API reaches the instance's queue by message: `ice_ext` asks
`playout_instances` for a playlist's current track and gets an answer, never
calling playout. (`playout_instances` gains a `now` request answered from the
instance's queue; `ice_ext` sends `{now, Name, Ref}` and receives
`{now, Ref, Track | none}`.)

**Library roots as runtime state**

- `GET /library/roots` → the roots now scanned.
- `PUT /library/roots` `{roots: [...]}` → replaces them. The store keeps them
  in Mnesia (a small `library_roots` record), so they survive a restart;
  `<library><root>` in `icecast.xml` becomes what a fresh directory starts
  from. On a change the store tells the scanner (`{library_roots, Roots}`,
  the message it already understands) and the scanner rescans at once.
- An unmounted folder's tracks leave the index on the next scan, and every
  playlist is re-resolved against it — the publish the store already does.

**Maintenance**

- `GET /library/problems` → files the scanner or a decoder could not read:
  ref, the reason, when — keyed by ref, since a file's unreadability is a
  fact about the library, not about the playlist that tried it. The decoder
  already logs these; it now also reports each one to the store by message,
  which keeps the latest per ref. A track that later decodes clears its
  entry.
- `DELETE /library/tracks/<ref>` → the station acts, in this order:
  1. write the audit row (below) — **before** touching the file;
  2. if an instance is playing that ref, tell it to stop the track and pick
     the next (the message is `{skip_track, Ref}`, answered by the instance);
  3. move the file to the trash directory (`<playlists><trash>`, a volume);
  4. the next scan drops it from the index and re-resolves playlists.
  A zip member is not deleted on its own: the request is refused with
  `409` and the archive's path named, since deleting one member means
  rewriting the archive.
- `GET /trash`, `POST /trash/<id>/restore`, `POST /trash/empty` → the grace
  window. A file older than the grace period (default 30 days) is removed by
  the station at start. Restoring moves it back and the scan picks it up.
- `GET /logs?q=&level=&limit=` → the last N lines of the station's error
  log, filtered. The station finds the file from its own config —
  `<paths><logdir>` joined with the `<logging><errorlog>` name, both
  already in `ice_config` — and reads a bounded tail of it. `ice_log` gains
  no export and `apps/ice` is not touched. It never serves the access log,
  which holds listener addresses.

**Audit** — a JSON-lines file the station writes (`<playlists>/audit.log`):
`{at, action, target, detail}` for every root change, deletion, restore and
trash emptying. The console shows the recent rows on Maintenance. The station
writes it because the station performs the actions; the console only asks.

### Tracing

- The service is instrumented with the OpenTelemetry SDK: every inbound
  request is a server span, every call to the station a client span with
  `traceparent` propagated. Span attributes name the playlist and the
  action, never the password.
- The **station** is not instrumented in this design. Its calls are the
  client spans the service emits; instrumenting Erlang is a later, separate
  piece of work, named here so it is not forgotten.
- **Backend:** this work adds an OpenTelemetry Collector and Jaeger to the
  station's compose stack, on an internal network. Jaeger's UI is reached
  through the existing reverse proxy on its own hostname, behind the same
  basic auth the other operator pages use. The collector's OTLP endpoint is
  not published off the host. Tempo (metrics and logs in one place) is a
  later step, not part of this.
- The exporter is opt-in by `OTEL_EXPORTER_OTLP_ENDPOINT`, as in janus; with
  it unset the service runs fully, with a no-op tracer.

### Deploy

Two services join `deploy/docker-compose.yml`: `console` (the image above)
and the tracing pair. The `console` service needs `STATION_ADMIN_PASSWORD`
and the station's API address (`http://station:9100`) in its environment,
and the trash directory lives on the playlists volume the station already
has (`/var/lib/station/playlists/trash`), so it needs no volume of its own. The console's container talks to `station` on the
internal network and to the collector; the browser reaches it through the
reverse proxy on `console.<hostname>`. The console needs no volume of its
own: the station owns the audit file and the trash.

## What is left to the builder

- The React component library's exact file set to take from janus, and how
  much of its `api.ts` pattern (query hooks, error toasts) to mirror.
- The session's signing key: generated at first boot and kept in a small
  volume, or derived from the admin password. **Call:** derived from the
  admin password with a fixed salt (HMAC), so there is no key to lose and a
  password change invalidates every session — the behaviour an operator
  would want.
- The poll interval for Now playing (two seconds is the suggestion) and
  whether the Status page polls at all or only on load.
- How `GET /logs` bounds its read (a tail of at most N bytes), so a huge log
  cannot be served whole.

## Out of scope, named for later

- Instrumenting the Erlang side.
- Editing tags, renaming and moving files.
- Server-sent events for live updates.
- Tempo, and metrics for the station.
