# Deploying station

The stack on the host runs one container: the `station` release (the
Icecast core, the cluster hooks idle on one node, and `playout` as a
source client), serving a music directory and reachable from Caddy over
the external `caddy-net`.

```
/opt/stacks/station/
  .env              secrets: source/admin passwords and the hostname
  icecast.xml       the station's config (rendered from deploy/icecast.xml)
  log/              station logs (bind mount)
  web/              static webroot (bind mount)
  source/           this repository (rsync'd, git excluded)
```

## First deploy

1. DNS: `radio.example.com` A → the host.
2. Caddy: replace the old `old.radio.example.com` block in `/etc/caddy/Caddyfile`
   with the `radio.example.com` block below, then reload.
3. On the host, under `/opt/stacks/station/`:
   - `.env` with `STATION_SOURCE_PASSWORD`, `STATION_ADMIN_PASSWORD`,
     `STATION_HOSTNAME`;
   - `STATION_SESSION_SECRET`, made with `openssl rand -hex 32`: it signs
     the console's sessions. `STATION_ADMIN_PASSWORD` signs an operator
     in to the console as well as administering the station.
   - `icecast.xml` rendered from `deploy/icecast.xml` with those
     passwords in place of `__SOURCE_PASSWORD__` / `__ADMIN_PASSWORD__`
     (chmod 600);
   - `docker compose build && docker compose up -d`.

Caddy block:

```
radio.example.com {
	import block_anthropic
	import block_anthropic_ua
	import block_bytespider
	import example_tls
	handle /stream* {
		reverse_proxy station:8000 {
			flush_interval -1
			header_up -Accept-Encoding
			transport http {
				compression off
				read_timeout 0
				write_timeout 0
				response_header_timeout 0
			}
		}
	}
	handle {
		reverse_proxy station:8000
	}
}
```

## Playlists API

The playlists API (`docs/superpowers/specs/2025-12-24-playlists-design.md`)
listens on its own port, not on the Icecast one. It is enabled by the
`<playlists>` element in `icecast.xml` and the matching settings in
`docker-compose.yml`:

- `STATION_API_PORT` in `.env` (default `9100`) is the port on the
  **host's loopback**. Docker publishes `127.0.0.1:<port>` only, so the
  API is reachable from the host and from nowhere else.
- `<port>` and `<bind>` in `icecast.xml` name the port and the interface
  **inside the container**. `deploy/icecast.xml` has `9100` and
  `0.0.0.0`: a published port is forwarded to the container's own
  address, so a service bound to its loopback would not be reached. The
  published loopback address is what keeps it private, not `<bind>`.
- `<dir>` is the Mnesia directory, on the `station-playlists` volume, so
  playlists survive a restart and an upgrade. Mnesia records the node
  name in the schema; do not change `-sname` in `vm.args` while the
  volume is in use.

Every request needs the admin password as a bearer token:

```
Authorization: Bearer <STATION_ADMIN_PASSWORD>
```

A request without it, or with a wrong one, gets `401`.

### Reverse proxy

The proxy runs on the host and forwards a hostname to
`127.0.0.1:9100`. Use whichever server you already run.

Caddy (add a site block; `example_tls` is the snippet the stack above
already uses):

```
api.radio.example.com {
	import example_tls
	reverse_proxy 127.0.0.1:9100
}
```

nginx (in the `http` context):

```
server {
    listen 443 ssl;
    server_name api.radio.example.com;
    ssl_certificate     /etc/nginx/certs/api.radio.example.com.pem;
    ssl_certificate_key /etc/nginx/certs/api.radio.example.com.key;
    location / {
        proxy_pass http://127.0.0.1:9100;
        proxy_set_header Host $host;
    }
}
```

## Console and tracing

One more service runs beside the station: the **console**, a web UI for
what is on air and for the station's playlists, library and files.

```bash
docker compose up -d            # builds the console image as well
```

The console can share the station's own hostname, with the Icecast
status page at `/status`; the routing is below. Its port is not
published on the host.

### Tracing

The console traces every request it handles and every call it makes to
the station, in OpenTelemetry's standard format (OTLP). Nothing is
collected until an endpoint is set; the console runs fully without one.

To collect the traces, set `OTEL_EXPORTER_OTLP_ENDPOINT` in `.env` to
any OTLP/HTTP endpoint, and restart the console. For Grafana Cloud, that
is the endpoint its "OpenTelemetry" data source shows, with
`OTEL_EXPORTER_OTLP_HEADERS` carrying its basic-auth header:

```
OTEL_EXPORTER_OTLP_ENDPOINT=https://otlp-gateway-<region>.grafana.net/otlp
OTEL_EXPORTER_OTLP_HEADERS=Authorization=Basic <base64 of the token>
```

Grafana reads traces from the store behind that endpoint; the console
only sends. No other setting changes.

### Routing when the console shares the station's hostname

The console owns a **fixed** set of paths, so those are routed to it by
name, and everything else falls to the station: the stream, the admin
API, and every playlist's mount, whose name is the operator's to choose.

```
station.example.com {
	handle /api/*         { reverse_proxy console:8200 }
	handle /assets/*      { reverse_proxy console:8200 }
	handle /console/*     { reverse_proxy console:8200 }
	handle /console       { reverse_proxy console:8200 }
	handle /listen/*      { reverse_proxy console:8200 }
	handle /availability  { reverse_proxy console:8200 }
	handle /radio.webmanifest { reverse_proxy console:8200 }
	handle /radio-sw.js   { reverse_proxy console:8200 }
	handle /login         { reverse_proxy console:8200 }
	handle /playlists     { reverse_proxy console:8200 }
	handle /playlists/*   { reverse_proxy console:8200 }
	handle /library       { reverse_proxy console:8200 }
	handle /logs          { reverse_proxy console:8200 }
	handle /maintenance   { reverse_proxy console:8200 }
	handle /favicon.svg   { reverse_proxy console:8200 }
	handle /favicon.ico   {
		rewrite * /assets/favicon.ico
		reverse_proxy console:8200
	}
	handle /icons.svg     { reverse_proxy console:8200 }
	handle /              { reverse_proxy console:8200 }
	handle /stream*       { reverse_proxy station:8000 }
	handle /admin/*       { reverse_proxy station:8000 }
	handle /status        {
		rewrite * /status.xsl
		reverse_proxy station:8000
	}
	handle                { reverse_proxy station:8000 }
}
```

Do not route the station by name and give the console the remainder: a
playlist's mount is not known in advance, and the console would answer
for it. Keep the console's path list in step with its pages.

A host that cannot reach Docker Hub, PyPI or npm builds the console with
its own base images and mirrors: set `CONSOLE_NODE_IMAGE`,
`CONSOLE_PYTHON_IMAGE`, `CONSOLE_UV_IMAGE`, `CONSOLE_NPM_REGISTRY` and
`CONSOLE_PIP_INDEX_URL` in `.env`. Unset, the build uses the public
registries.

## Check

The deployment has its own checks, apart from the Erlang suite, because
they run the release and the container rather than the library:

```bash
scripts/test-deploy.sh
```

It runs `test-entrypoint.sh` (the fleet cookie, the node's umask, a restart
over an existing cookie) and `test-upgrade.sh` (a live relup with a source,
a listener and ICY metadata).

```bash
curl -sS -o /dev/null -w '%{http_code}\n' https://radio.example.com/status.xsl
curl -sS https://radio.example.com/status-json.xsl | jq '.icestats.source | {mount, listeners, server_name, title}'
curl -sS -D - --max-time 3 https://radio.example.com/stream -o /tmp/x.mp3 && file /tmp/x.mp3
```

With the playlists API enabled and proxied:

```bash
curl -sS -o /dev/null -w '%{http_code}\n' https://api.radio.example.com/playlists   # 401 without the token
curl -sS -H "Authorization: Bearer $STATION_ADMIN_PASSWORD" https://api.radio.example.com/playlists
```

## A second node

The release is one node by default: `station@localhost`, distribution on
the loopback interface, and no peers. A second station joins it as a
peer of an Erlang cluster, and every node then answers any mount as a
standalone Icecast would, whichever node the source connected to. Nothing
changes on the wire: no new endpoint, header or stats tag, and a node
with no `<cluster>` behaves exactly as before.

Four settings make a node addressable. They are read from the
environment at boot, and unset they are the single-node defaults, so an
existing installation is unaffected:

| Setting | Default | A second node |
|---|---|---|
| `STATION_NODE_NAME` | `station@localhost` | its own name, e.g. `station-b@station-b` |
| `STATION_EPMD_ADDRESS` | `127.0.0.1` | the address its peers reach epmd on, e.g. `0.0.0.0` |
| `ERL_AFLAGS` | unset | `-kernel inet_dist_use_interface '{<ip>}'` to pin one interface, or unset to listen on every interface. It takes a term, so it goes here and not in `vm.args`, whose environment substitution cannot carry a tuple's braces. A wildcard (`0.0.0.0`) is refused by `inet_tcp`. |
| `STATION_CLUSTER_COOKIE` | unset | the cookie every node shares. Unset, the release generates one, as a single node always has. |

The node name's host part must resolve where the node runs. In Compose,
a network alias with that name is enough: `station-b@station-b` with the
service aliased as `station-b` on the network the nodes share.

Then name one peer in the new node's `icecast.xml`: that is the whole
bootstrap. `pg` finds the rest, and the nodes exchange their mounts in
both directions, so a late joiner is never left out of date.

```xml
<cluster>
    <node>station@station</node>
</cluster>
```

Two rules hold for a fleet:

- **A node's name must not change while its playlists directory is in
  use.** Mnesia records the node name in the schema. Set the name when a
  node is first deployed, and keep it.
- **Each node reads its own `icecast.xml`.** A `<mount>` block applies on
  the node the source connects to, and a playlist lives on the node that
  created it. Create a playlist on the node that should own its mount.

### An edge without a duplicate channel

The Compose service `station-b` joins the first node and serves its mounts.
Leave both `PLAYOUT_DIR` and `PLAYOUT_MOUNT` unset on this service. Setting
the directory starts an independent source even when no playlist exists.
Library roots remain available for explicitly managed playlists. The edge
does not replicate a lost source's audio. A fallback needs its own live
source or a configured fallback file.

### Managed cluster nodes

The [fleet runbook](FLEET.md) covers one-command agent setup, monitoring,
programming, routing, standby preparation and deployment tools.

Operators use **Fleet → Cluster** at `/console/cluster`. Existing peers
remain unmanaged. The new supervisor requires a fresh release install.
Keep the Console gateway independent of the grant it issues.

| `STATION_MANAGED_ROLE` | Hosts sources | Accepts local listeners | Drain behavior |
| --- | --- | --- | --- |
| `origin` | Yes | No | No local traffic to drain |
| `edge` | No | Yes | Refuse new listeners |
| `hybrid` | Yes | Yes | Refuse new listeners and keep serving sources to peers |
| Unset | Yes | Yes | Unmanaged unless the legacy `STATION_MANAGED_EDGE=1` selects edge mode |

1. Use a persistent `CONSOLE_DATABASE` and serve Console over HTTPS.
   Restoring a backup may restore old grants. Review revocations before
   accepting agent traffic.
2. Provision the node name, trusted distribution connection, shared cookie
   and bootstrap peers separately. See [public IPs](#distribution-over-public-ips).
   Keep the local management port on loopback, outside public proxy routes.
3. Configure the local playlists API and select the node's role. The
   sample Compose setting applies only to `station-b`. Leave `PLAYOUT_DIR`
   unset for an edge. An origin or hybrid may run playout on a unique mount.
   Remove the node from listener routing and recreate it to start isolated.
4. Choose **Invite node** and enter the exact Erlang name and matching role.
   Share the one-time token privately. It expires in 15 minutes. Give the
   agent the local `STATION_ADMIN_PASSWORD` through its service environment.
   Use Python 3 and a private writable directory for its state.

   ```sh
   python3 scripts/station-edge.py https://radio.example.com --port 9101 \
       --state /var/lib/station-agent/member.json --claim-only
   ```

5. Enter the invitation at the hidden prompt. Start the same command
   without `--claim-only` under a service manager. For interactive use
   `--claim` both enrolls and starts renewal. The owner-only state file
   holds the per-node credential. Console stores digests. Changing the
   role requires a new invitation and state file.
6. Confirm the pending name and role with the node operator before
   choosing **Approve**. Wait for a fresh active report, peer connectivity
   and the expected mount owners before routing traffic.

The agent checks in every five seconds. **Drain** returns HTTP 503 to new
local listeners. Existing connections continue. Route new traffic elsewhere
first. **Drained** requires a fresh report and zero local listeners. A
hybrid can still have remote listeners on its sources. **Resume** admits
local listeners again. **Revoke** invalidates the credential and isolates
the cooperating node on the next check. After 20 seconds without renewals
the node disconnects peers and closes local listener sockets, including
during a Console outage. Local playout can continue in isolation. Remote
listeners need a separately configured fallback to stay connected.

#### Removing a node

In **Fleet → Cluster**, use **Cancel invitation** to invalidate an
unclaimed ticket. **Remove record** clears an invitation with no known
peer. An unclaimed invitation can coexist with an independently configured
peer. Canceling that invitation leaves its connection open.

1. Reroute traffic, drain local listeners where possible and move any
   sources that must stay on air. Review the node's hosted mounts.
2. Choose **Remove node** under **Node membership** or **Unmanaged peers**
   and type the exact node name. Console checks the current membership
   revision and mount list again. A changed list requires a new review.
3. Verify the peer disappears from **Network** and check **Recent activity**.
   The gateway disconnects it and stops dialing that name. Console deletes
   the grant and distributes the exclusion on managed agents' next check.
   Update the gateway, Console, managed releases and agent scripts together.
   Keep the Console database and the station playlists directory persistent.
   The latter stores exclusions in `station-removed.json`.
4. For permanent retirement, stop the remote service and agent, remove
   bootstrap entries on all hosts and withdraw transport access as described
   below. A peer can still initiate distribution handshakes while it has
   transport credentials. Unmanaged peers do not receive fleet policy.
   Console preserves host files, media and activity history.

To readmit a removed name, send a new invitation, enroll with a fresh
agent state file and approve the request. Only approval lifts the exclusion.

For the Linux installer, follow [Connect a device](FLEET.md#connect-a-device).
The generated Docker configuration initiates distribution toward the
gateway. Permit its address at the gateway and keep both management ports private.

### Distribution over public IPs

Use [OTP 27 distribution over TLS](https://www.erlang.org/docs/27/apps/ssl/ssl_distribution.html)
on every peer. The supplied Docker entry point sources `distribution.sh`.
Configure these settings on each node via a deployment-specific Compose
override. Never add the certificates, cookie or real addresses to git.

```yaml
services:
  station:
    environment:
      STATION_DIST_TLS_DIR: /run/station-tls
      STATION_DIST_PORT: "24861"
    volumes:
      - /etc/station/tls/gateway:/run/station-tls:ro
```

- Place `ca.pem`, `node.pem` and `node.key` in the directory. Use a dedicated
  fleet CA and one certificate per node with both client and server usage
  and a DNS SAN matching the host after `@`. Make the files readable by
  the container user (UID 10001). Keep the signing key outside containers.
  Renew before expiry and restart each node with its new certificate.
- The fixed port uses OTP's `-erl_epmd_port` and `-start_epmd false`.
  Use the same port on all peers. Keep EPMD private. The release runs
  in the foreground under Docker. Plain relx control RPCs cannot connect
  to the TLS listener.
- In a three-node fleet the two gateway nodes can both initiate connections
  to a hybrid. Give both a resolvable mapping for the hybrid hostname and
  add its full node name to their `<cluster>` blocks. The hybrid can accept
  both connections without initiating any. Configure a local fallback on
  the hybrid source mount pointing at a separate gateway mount.
- For one inbound port, publish the hybrid distribution listener only to
  host loopback (for example `127.0.0.1:24860:24861`). Forward TCP 24861
  to that loopback socket with a host TCP proxy that preserves end-to-end
  TLS. Allow only the gateway public IP in the cloud firewall, host firewall
  and proxy. Leave the listener and management ports private. No public
  inbound distribution rule is required at the initiating gateway.
- Approval gates a cooperating node. For permanent removal withdraw
  network access, remove the peer from the gateway configuration and
  rotate shared credentials and certificate trust. Revoke alone cannot
  prevent a host administrator from disabling the local agent.

Run `STATION_TEST_AGENT=1 scripts/e2e-cluster.sh` for a local two-release
test with mutual TLS, HTTPS Console, a supervised agent restart path and
generated audio. It requires uv and OpenSSL in addition to the usual tools.

### Test across two hosts

Use two Docker hosts connected by Tailscale and reachable through SSH
aliases. Install the same Station image on each host. Use a trusted private
network where both peers can reach TCP ports 24860 and 24861 on each
other's Tailscale IPv4 addresses. The `--port` option selects another pair
of consecutive ports. Both hosts need Python 3. The local runner needs
Python 3, SSH and FFmpeg.

```sh
python3 scripts/e2e-two-hosts.py radio-origin radio-edge station:local
```

The script checks the image IDs, creates disposable nodes, and publishes
only the distribution ports on the private addresses. Test audio and HTTP
stay inside the containers except for generated audio exchanged between
nodes and the captures returned over SSH for decoding. The test uses a
fresh cookie, no production credentials and no mounted library.

A source on the origin sends a 440 Hz tone. The edge provides an 880 Hz
standby. Both nodes must report one listener on the origin mount. After
the origin stops, the recording from the same listener must contain both
tones in order. After restart, a new connection through the edge must
receive 440 Hz again. This exercises node shutdown, fallback and rejoin.
It does not measure the maximum audio gap or prove automatic failback.
The runner removes the test containers on exit. If SSH is interrupted,
check both hosts for the exact test container name printed at startup.

## Upgrade

The container runs one version per image, so a new version is a rebuild and
a restart — listeners reconnect from their players:

```bash
rsync -a --delete --exclude _build ./ <host>:/opt/stacks/station/source/
ssh <host> 'cd /opt/stacks/station && docker compose build && docker compose up -d'
```

That is **not** a hot code upgrade: the node restarts and the mount re-mounts
when `playout` reconnects. An in-place relup (listeners keep their sockets)
needs a long-lived `RELEASE_ROOT` on the host, outside Docker; the scripts
and the policy for that are in [`deploy/UPGRADES.md`](UPGRADES.md).

### Public listening and observer access

Update the shared-host routes above before switching builds. Serve the player
at `/`, channel links at `/listen/<channel>`, and the operator home at
`/console`. Keep `/status`, `/status-json.xsl` and audio mounts on the station
upstream. Avoid mount names that collide with console routes. Test the
public paths through the proxy, since the frontend development server alone
does not serve station audio. In a signed-out browser, start a channel,
toggle the studio and check that the audio connection stays open.

The new session format requires signing in again. For a Network-only account,
set `CONSOLE_OBSERVER_PASSWORD` and optionally `CONSOLE_OBSERVER_USERNAME`
(default `observer`) on the console service. Use a separate name and password
from the administrator. Leave the password empty to disable observer login.
Check that the observer reaches `/console/network` and cannot edit playlists.
Use the persistent database below to keep revocations across restarts.

### Daily playlist selection

With Python 3.9+ and timezone data installed, copy
[schedule.example.json](schedule.example.json) and adapt the playlist name,
timezone and selectors to your library. Use an existing playlist. On the
station host, supply `STATION_ADMIN_PASSWORD` through the service environment.
Run from the repository root against the loopback management port.

```sh
python3 scripts/station-schedule.py deploy/schedule.example.json
python3 scripts/station-schedule.py deploy/schedule.example.json --apply
```

The first command previews changes. The second replaces the playlist's
selectors for everyone, preserving its order setting. Empty previews fail.
The last daily slot carries over past midnight. A single timer can run the
apply command every minute. Avoid concurrent edits, since the next invocation
will restore the scheduled selection. Stop the timer before restoring a
manually saved playlist. A change takes effect after the running track ends.
This does not guarantee an exact on-air start time.

### Console storage and accounts

The Compose console runs one worker with `CONSOLE_DATABASE` set to
`/srv/state/console.sqlite3` in the dedicated `console-state` volume. Outside
Compose set this to a writable local file. Omitting it uses temporary memory,
disables the timer and leaves no history after exit. Keep one scheduling
worker per station. Back up the volume separately from playlists and media.

The Network page shows a live view plus a 24-hour summary. Samples are taken
about every 30 seconds even with the page closed. An unavailable sample
contributes no listener count. The console keeps the last 10,000 mutation
records and displays the newest 100 under **Operations → Logs → Recent console actions**. Records contain the
account name, method, route, response status and timestamp. Direct station
API calls bypass this console log.

Use a secret manager or private environment file for `CONSOLE_ACCOUNTS`.
It accepts a JSON array. Replace the illustrative values before use.

```json
[
  {"username":"host","role":"dj","mounts":["/city"],"password":"<unique-password>"},
  {"username":"producer","role":"operator","password":"<different-password>","totp":"<base32-seed>"}
]
```

| Role | Access |
| --- | --- |
| operator | All console controls, including programming and imports |
| dj | View assigned playlists and skip for everyone on those mounts |
| observer | Read the Network page and its history |

Use a distinct password per account. Configure a unique Base32 authenticator
seed in the matching authenticator app and the account's optional `totp`
field. The primary administrator uses `CONSOLE_ADMIN_TOTP`. Provision seeds
out of band. Sign-in checks six-digit codes for the current 30-second window.
Keep clocks synchronized. There is no enrollment or recovery-code UI.

The first upgrade to account-bound sessions requires everyone to sign
in again. With a persistent database, Console retains sessions for
unchanged accounts across restarts. Without one, every restart ends all
sessions. Agent credentials are separate.

**Enroll or recover a named account**

1. Verify the intended user and scope through your existing operator
   process. Give a DJ only the playlist mounts they control. Confirm
   another administrator can sign in before changing operator access.
2. Create or update the account in the private configuration. For a lost
   device replace both the password and the TOTP seed. Transfer the new
   seed privately to the user's authenticator. Never put it in an issue,
   command argument, browser URL or repository.
3. Restart the single Console worker with the new configuration. Check
   agent renewals before the lease deadline. A change to the password,
   role, TOTP seed or mount assignment ends that account's prior sessions.
   Reverting the change later does not reactivate them.
4. Check the previous session is rejected and sign in with the new
   credentials. Confirm the visible mounts and role. An observer sees
   Network only. A DJ sees the assigned desk.
5. To withdraw access, remove the entry and restart Console. When restoring
   an old database, rotate `STATION_SESSION_SECRET` before serving requests
   to invalidate sessions from the restored snapshot. The primary
   administrator uses the station admin password and separate TOTP setting.

### Programming

At **Playlists → Programming** (`/console/programming`), use the weekly
editor or edit the JSON for one existing playlist. **Preview 24 hours**
checks the draft against the current library without saving it or changing
playout. The first row is the active slot. The view resolves up to 12 slots
and reports how many remain. An empty match leaves the previous selection
and order in place. Set a slot’s optional `order` to `sorted` or `shuffle`,
or omit it to retain the active order. Start
with [the example](schedule.example.json). Each optional `weekly` key from
`mon` to `sun` replaces that day's complete slot list. The last slot from
the previous day remains active until the first local start time. The worker
recomputes the current wall-clock slot on startup and at each poll. A skipped
clock hour picks up the latest applicable slot, and a repeated hour uses the
displayed time again. Leave `enabled` false until ready to affect listeners.
The separate command-line helper follows its own explicit `--apply` flag.
Run only one writer. Disabling the timer leaves the current selection in place.

Set `public` true only for material intended for publication. The guide at
`/api/radio/<playlist>` includes the local date, timezone, program times,
labels and up to 12 observed title changes from the last day. Review labels
and title tags first. Selector values and library references stay private.
Polling may miss short tracks. The player can operate without this guide.

For a prerecorded program, place local recordings and optional station IDs
in play order. FFmpeg and ffprobe are required. The example renders each
input with a −16 LUFS target and joins the segments with one-second fades.

```sh
python3 scripts/render-program.py opening.wav station-id.wav closing.wav \
    --title "Evening program" --fade 1 --output evening.flac
```

Each input must last longer than twice the fade. Publish the rendered file
in a scan directory. The resulting file is a single track with one title.
This operation runs offline and leaves existing output files intact.

### WAV imports

Imports are off by default. Configure `CONSOLE_IMPORT_DIR` in a Compose
override for the console and mount a dedicated writable directory there.
Give UID 10002 write access. Mount that same directory on the station beneath
a scanned root. Keep the rest of the library read-only. Set the proxy body
limit to accommodate the 128 MiB file limit. Use a local filesystem with
hard-link support. The Library page displays available storage and accepts
mono or stereo PCM WAV. The console stages each file, checks its frame count
and names it from the format and PCM content. Duplicate imports in that
directory are refused. The fingerprint does not compare lossy encodings or
existing arbitrary filenames. A failed upload does not publish a partial WAV.

### Restore a console backup

Run the helper on a host with access to the database. It uses SQLite's online
backup API, checks the copy and refuses to overwrite an existing file.

```sh
python3 scripts/console-backup.py console.sqlite3 backup.sqlite3
python3 scripts/console-backup.py backup.sqlite3 restored.sqlite3
```

Before activating the restored copy, stop the console, check file ownership,
review enabled schedules, set `CONSOLE_DATABASE` to the restored path and
rotate the session secret. Retain the original database until access, history
and scheduled selections have been checked. This restores only console data.
