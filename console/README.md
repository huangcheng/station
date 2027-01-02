# The station console

A web console for the station: what is on air, the playlists, the
library, the log, and the maintenance of its files. It is an HTTP client
of the station's API. Optional SQLite storage keeps console state and a
separate opt-in import directory accepts WAV files. Station Radio is at
`/`. Use `/console` for the studio. The operator sidebar has six destinations.
Use Cmd+K or Ctrl+K to search all views. Existing bookmarks still work.

| Section | Common tasks |
| --- | --- |
| Status | See all channels at `/console#status`, filter by air status and open the studio |
| Playlists | Edit a playlist or use Programming at `/console/programming` to preview the next day |
| Library | Find tracks, then use Maintenance to review problems and restore files |
| Routing | Choose public channels and check where a new listener would go if sources stop |
| Operations | Review audience coverage and incidents, then open Logs at `/logs` for recent Console actions |
| Fleet | Inspect Topology, see observed connections on Network or manage membership in Cluster |

Observers have Network access only. DJs use the assigned-mount desk.

Operators can invite and approve cluster nodes, inspect connectivity,
drain or resume traffic, revoke grants and remove managed or unmanaged
peers at `/console/cluster`. Removing a peer keeps the activity log.
Canceling an unused invitation leaves independent connections intact.
See [managed cluster nodes](../deploy/README.md#managed-cluster-nodes)
for agent enrollment, network requirements and lease expiry.
See [deployment settings](../deploy/README.md#console-storage-and-accounts).

- `backend/` — a FastAPI service. It holds the admin password, signs an
  operator in, and calls the station's API on the browser's behalf.
  Every request is traced with OpenTelemetry.
- `frontend/` — a React single-page app in the janus design system.

## Fleet operations

| Page | Operator workflow |
| --- | --- |
| `/console/fleet` | Inspect gateway links and reports, set display names, regions, capacity and maintenance windows |
| `/console/cluster` | Enroll, approve, drain, revoke or remove nodes |
| `/console/operations` | Inspect listener demand, probes, notifications, incidents and channel changes |
| `/console/routing` | Publish named channels with primary and standby sources and a live override |
| `/console/programming` | Edit daily slots, weekday replacements and public guide labels |
| `/availability` | Share aggregate public health over seven days without requiring a session |

Read the [fleet runbook](../deploy/FLEET.md) before enabling checks,
notifications or public edge routing.

## Run it

The station's API on its own port, then:

```bash
cd backend
export STATION_URL=http://127.0.0.1:9100
export STATION_ADMIN_PASSWORD=...      # the station's admin password
export SESSION_SECRET="$(openssl rand -hex 32)"
export OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:4318   # optional
uv sync
uv run uvicorn app.main:create_app --factory --host 127.0.0.1 --port 8100
```

In another terminal:

```bash
cd frontend
npm install
npm run dev          # http://127.0.0.1:5173, /api proxied to :8100
```

## Test it

```bash
(cd backend && uv run pytest -q)
(cd frontend && npm test && npm run build)
```

The design lives in `docs/superpowers/specs/2026-12-24-console-design.md`
at the repo root; the station's API it calls is documented in the root
`README.md`, under Playlists.
