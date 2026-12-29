# The station console

A web console for the station: what is on air, the playlists, the
library, the log, and the maintenance of its files. It is an HTTP client
of the station's API and nothing else; it never touches the station's
data or its music.

- `backend/` — a FastAPI service. It holds the admin password, signs an
  operator in, and calls the station's API on the browser's behalf.
  Every request is traced with OpenTelemetry.
- `frontend/` — a React single-page app in the janus design system.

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

## Broadcast studio

Sign in and choose **Open studio** on Status, or visit `/#studio` while
signed in. The studio loads Three.js on demand. Without WebGL the channel,
listening and skip controls remain available.

**Listen** connects this browser to the selected playlist mount. Stopping
listening, changing channels or leaving the studio releases that connection.
**Skip for everyone** advances the station playlist. The sign follows the
playlist's broadcast state even when local listening is off. Tap the sign to
listen and the desk map to cycle channels. The map is decorative. The meters
use audio from the local player when Web Audio is available.

The origin serving the console must route playlist mount paths to Icecast
for playback. See the shared-host routing example in
[the deployment guide](../deploy/README.md). The default Vite dev proxy
only handles the management API. Local-clock lighting works without location
permission. Choosing solar lighting uses a one-time browser position, rounded
to a tenth of a degree and kept in memory.

## Test it

```bash
cd backend && uv run pytest -q
cd frontend && npm test && npm run build
```

The design lives in `docs/superpowers/specs/2026-12-24-console-design.md`
at the repo root; the station's API it calls is documented in the root
`README.md`, under Playlists.
