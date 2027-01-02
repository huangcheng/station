# Station

Station is a self-hosted internet radio server built with Erlang/OTP.
Run one server or connect a source to one node and serve listeners from
another. Existing Icecast clients use the same mount URLs in either setup.

The server accepts `SOURCE`, `PUT` and Shoutcast sources and delivers audio
with ICY metadata. It supports authentication, relays, fallback mounts,
YP directory listings, web status pages and the Icecast admin API. The
[Icecast 2.4 documentation](https://www.icecast.org/docs/icecast-trunk/)
and the Icecast 2.4.4 source define the wire behavior.

[Run Station](#run) · [Connect a source](#connect-a-source) ·
[Listen](#listen-and-inspect) · [Operator console](console/README.md) ·
[Deploy a fleet](#deploy-a-fleet) · [Maintain a fleet](#maintain-a-fleet) ·
[Clustering](#cluster) · [Roadmap](ROADMAP.md)

## Roadmap

**Station Console** is the authenticated workspace for managing playlists,
the library, logs and broadcasts. **Station Radio** is the public
player at `/`, with an optional 3D broadcast studio. Listening and
station administration have different permissions.

Open **Status** (`/console#status`) on your Console host to see every
channel. **Playlists → Programming** lets you preview a day of selections
before saving. Use **Library → Maintenance** for file recovery and
**Operations → Logs** to review recent Console actions.

Use **Fleet → Cluster** at `/console/cluster` to inspect connections and
[manage origins, listener edges and hybrid nodes](deploy/README.md#managed-cluster-nodes).
Enrollment is optional. Existing peers remain visible without an agent.

Use [Fleet, Operations and Routing](deploy/FLEET.md) for node profiles,
audio monitoring, incident history, regional edges, live DJ windows and
standby selection. The public [availability view](deploy/FLEET.md#monitoring)
reports observed checks. See the [verification record](docs/superpowers/plans/2026-12-30-fleet.md)
for local evidence and the remaining live rehearsals.

See [console setup](deploy/README.md#console-storage-and-accounts) for the
DJ desk, observer access, authenticator codes and history. The
[programming guide](deploy/README.md#programming) covers optional daily and
weekly schedules, public labels and offline program rendering.

| Milestone | Release goal |
| --- | --- |
| v0.1 | Get a single node on air in five minutes after installing prerequisites. |
| v0.2 | Verify everyday operator workflows against a running station. |
| v0.3 | Let visitors listen without signing in, with or without the 3D studio. |
| v0.4 | Verify distributed playback and recovery through node loss and partitions. |
| v0.5 | Show operators live node health, mount ownership and fallback events. |
| v0.6 | Validate scheduled playout and media library changes. |
| v0.7 | Verify operator permissions and audit history across restarts. |
| v0.8 | Verify the optional studio on mobile and desktop. |
| v0.9 | Measure compatibility and sustained load. |
| v1.0 | Publish compatibility results, capacity measurements and tested recovery procedures. |
| v1.1 | Pair Linux devices, manage their libraries, playlists and schedules, and switch locally staged agent builds from Fleet. |

The [device reliability checks](docs/superpowers/plans/2027-01-03-device-reliability.md)
cover warm library restarts, agent rollback and listener recovery on
disposable nodes. Clean installs on both target architectures remain a release check.

The [v0.4–v1.0 verification report](docs/superpowers/plans/2027-01-02-release-evidence.md)
includes a recovery matrix, tests with 64 listeners on each release
variant and the checks still required before promotion.

See the [implementation checklist](docs/superpowers/plans/2026-12-29-station-platform.md) for current limits and remaining work.
The [full roadmap](ROADMAP.md) describes how to verify each goal. Some
capabilities already exist, including [playlists](#playlists) and
[cross-node listening](#cluster).

## Requirements

- Erlang/OTP 27 for the server and release checks
- rebar3
- FFmpeg and FFprobe for playout, audio probes and generated-audio tests
- OpenSSL for TLS tests, Python 3 and curl for the release checks

The Erlang server has no third-party package dependencies. The optional
[console](console/README.md) has its own frontend and backend toolchains.

## Layout

The [architecture decision](docs/adr/0001-core-and-extensions-are-separate-apps.md)
explains how the server stays independent of Station features.

- `apps/ice/` — the Icecast 2.4.4 server, and nothing else. Complete on its own.
- `apps/ice_ext/` — clustering and playlist management, connected through `ice_hooks`.
- `apps/playout/` — a source client that streams a music directory into the
  server. It touches the core nowhere: it opens a `SOURCE` connection.
- `console/` — the React operator interface and its FastAPI service.

See the [design](docs/design.md) and [project instructions](AGENTS.md)
for implementation details and contribution guidelines.

## Build and test

```bash
rebar3 compile
epmd -address 127.0.0.1 -daemon  # local distribution tests on a fresh host
rebar3 eunit          # wire-level suite: real sockets, test-owned sources
rebar3 xref
rebar3 as prod release   # station: the core and the extensions
rebar3 as core release   # the core alone: an Icecast server with no station-only feature
scripts/e2e-cluster.sh   # two real release processes, ffmpeg sources, cluster
scripts/e2e-playlists.sh # one release process: the playlists API, two mounts, listeners
```

`scripts/e2e-cluster.sh` boots two copies of the release with distinct node
names and checks the cluster from the outside: a real source on one node, a
listener on the other, stats agreement, and a fallback that exists only in
the source node's config. It needs `ffmpeg` and `curl`.

With `uv` and OpenSSL installed, run `STATION_TEST_AGENT=1 scripts/e2e-cluster.sh`
to exercise enrollment, drain, removal and audio recovery over a local TLS cluster.

`scripts/e2e-playlists.sh` boots one copy of the release with a
`<playlists>` element and drives what a dashboard would: it creates two
playlists over generated audio through the JSON API (one by `genre`, one
by `folder`), listens on both mounts, deletes one and checks that its
listener is closed while the other keeps streaming, and that every route
answers `401` without the token. It needs `ffmpeg` and `curl`.

## Run

```bash
rebar3 shell          # reads apps/ice/config/icecast.xml
```

or the release:

```bash
_build/prod/rel/station/bin/station foreground
```

Override the config with `ICE_CONFIG=/path/to/icecast.xml`. Edit
`apps/ice/config/icecast.xml` for the listen port, passwords, webroot and logdir.

## Connect a source

```bash
ffmpeg -re -f lavfi -i sine=frequency=440 -c:a libmp3lame -b:a 128k -f mp3 \
  -content_type audio/mpeg -ice_name "My Show" \
  icecast://source:hackme@127.0.0.1:8000/live
```

## Listen and inspect

```bash
curl -sSI -H 'Icy-MetaData: 1' http://127.0.0.1:8000/live   # ICY headers
curl -s  http://127.0.0.1:8000/live.m3u                      # playlist
curl -s  http://127.0.0.1:8000/status-json.xsl               # JSON status
curl -s  http://127.0.0.1:8000/status.xsl                    # web status
curl -s -u admin:hackme http://127.0.0.1:8000/admin/stats    # raw XML
curl -s -u admin:hackme "http://127.0.0.1:8000/admin/metadata?mount=/live&mode=updinfo&song=Title"
```

## What the config honours

The station reads the `icecast.xml` a standard Icecast 2.4.4 uses. Most
of it behaves as documented. Two groups do not, and say so:

- **Accepted, with no effect.** `<threadpool>` and a listen-socket's
  `<so-sndbuf>` tune a C server's threads and socket buffers. Erlang/OTP
  has no thread pool to size and manages its own buffers, so these are
  read and kept, and nothing reads them.
- **Accepted, with a notice at start.** `<security>`'s `<chroot>`,
  `<changeowner>`, `<user>` and `<group>` drop root privileges and set
  file ownership. The station runs unprivileged in its own root already,
  so each one that is set logs one line saying it does not apply.

A few of Icecast's names have a counterpart under another name, and
both are accepted; the Icecast name works in every case:

| Icecast | Also read as | Note |
|---|---|---|
| `<ssl>` on a listen-socket | `tls` | a `<ssl>` listener needs `<ssl-certificate>` |
| `<ssl-certificate>`, `<ssl-allowed-ciphers>` | `tls-certificate`, `tls-allowed-ciphers` | ciphers are named in OTP's form, e.g. `TLS_AES_128_GCM_SHA256`, not OpenSSL's |
| `<mime-types>` | | a mime.types file; unset, a built-in map answers |

Two mount settings are worth knowing, since they change what listeners
see. `<hidden>1</hidden>` keeps a mount off the public status pages while
it still streams to anyone who knows the URL; the admin API still lists
it. `<no-yp>0</no-yp>` keeps a mount off every directory whatever
`<public>` says; any other value clears that.

## Reload

Send the server `SIGHUP` to re-read `icecast.xml` and reopen the logs. A
config that fails to parse leaves the previous one running and logs the error.

## Upgrades

Every `gen_server` implements `code_change/3` and a patch is applied in
place with `release_handler`, so listeners keep their sockets across a
version switch:

```bash
./scripts/build-release.sh          # fresh install -> _build/releases/station-<vsn>.tar.gz
./scripts/prepare-upgrade.sh 0.1.1  # patch against the installed 0.1.0
RELEASE_ROOT="$HOME/station" ./scripts/upgrade.sh 0.1.1
```

Compatible patches only — module code, no change to startup, supervision,
`vm.args` or the app layout; anything else is a fresh install. The policy,
the refusals and the Docker caveat are in [`deploy/UPGRADES.md`](deploy/UPGRADES.md).
`./scripts/test-upgrade.sh` proves a live relup with a real source and listener.

## playout — stream a music directory

`playout` is a separate application (`apps/playout`) and a separate source
client: it watches a directory of music files, zip albums included, and
pushes one continuous MP3 stream into the server as an ordinary `SOURCE`.
The core treats it like any other source. Peers can serve the live mount
while its source is available.

```bash
PLAYOUT_DIR="$HOME/Music" \
PLAYOUT_URL="http://127.0.0.1:8000" \
PLAYOUT_PASSWORD=hackme \
PLAYOUT_ADMIN_PASSWORD=hackme \
playout
```

When `playout` is in the release (`rebar3 as prod release`) its settings
come from the environment of the node's process; a node without
`PLAYOUT_DIR` starts it idle and never creates the mount.

| Env | Default | Meaning |
|-----|---------|---------|
| `PLAYOUT_DIR` | — (required) | the directory to watch, recursively |
| `PLAYOUT_URL` | `http://127.0.0.1:8000` | the server to push to |
| `PLAYOUT_MOUNT` | `/playout` | the mount |
| `PLAYOUT_PASSWORD` | — (required) | the source password |
| `PLAYOUT_ADMIN_PASSWORD` | — (required for titles) | admin password, for `/admin/metadata` title updates |
| `PLAYOUT_BITRATE` | `192` | MP3 bitrate, kbps |
| `PLAYOUT_CROSSFADE_MS` | `0` | Overlap adjacent tracks by up to 2000 ms. Requires FFmpeg with `-readrate_initial_burst`. |
| `PLAYOUT_NORMALIZE` | `0` | Set to `1` for dynamic normalization. This adds processing delay. |
| `PLAYOUT_ORDER` | `sorted` | `sorted` (albums in directory order) or `shuffle` (whole albums shuffled each pass) |
| `PLAYOUT_SCAN_MS` | `5000` | directory poll interval |
| `PLAYOUT_NAME` | `playout` | `ice-name` |
| `PLAYOUT_API_PORT` | `0` | loopback control API port (0 picks a free one) |

`playout` needs `ffmpeg` and `ffprobe` on `PATH` (with `libmp3lame`). The
control API binds to loopback only:

```bash
curl -s 127.0.0.1:$PLAYOUT_API_PORT/now     # what is playing (JSON)
curl -s 127.0.0.1:$PLAYOUT_API_PORT/queue   # what is next
curl -s -X POST 127.0.0.1:$PLAYOUT_API_PORT/skip   # end the current track
```

The directory is scanned recursively, so an `Artist/Album/Track.flac`
tree works; a `.zip` anywhere in it is an album too. **Albums are
directories (or zip archives), kept whole and in track order** (natural:
track 2 before track 10); `PLAYOUT_ORDER=sorted` plays albums in
directory order, `shuffle` shuffles whole albums, never chopping one up.
A `zip` album's audio members are decoded straight from the archive
(member cap 512 MB). A file `ffmpeg` cannot decode is logged and skipped.
When the directory is empty, `playout` keeps the mount up with silence
rather than dropping it. It reconnects with backoff (1, 2, 4 … 30 s)
whenever the server goes away, and the encoder keeps running across
reconnects.

## Playlists

`playout` streams one directory on one mount. Playlists build on it: a
library that spans several roots, selectors over the library's tags, and
one mount per playlist. Each playlist is its own `playout` instance,
pushing its own `SOURCE` into the server. Peers can serve that mount.
The playlist and its media stay on the origin unless you separately
[stage a library and mirror its selectors](deploy/FLEET.md#automation-and-standby-media).

It is a station-only feature, enabled by a `<playlists>` element in
`icecast.xml`:

```xml
<playlists>
    <port>9100</port>                     <!-- the API's own port -->
    <bind>127.0.0.1</bind>                <!-- loopback unless told otherwise -->
    <dir>/var/lib/station/playlists</dir> <!-- where playlists are kept (Mnesia) -->
    <library>
        <root>/srv/music/ost</root>
        <root>/srv/music/ambient</root>
    </library>
</playlists>
```

With the element present, the library is scanned once for every playlist,
and a playlist's tracks are selected from it. Without it, nothing changes:
`PLAYOUT_DIR` keeps its meaning and no API listens.

### The API

The API listens on its own port, never on the Icecast one, and every
request carries the station's admin password as a bearer token. A request
without it, or with a wrong one, is `401`.

```bash
TOKEN="Authorization: Bearer $ADMIN_PASSWORD"
curl -s -H "$TOKEN" 127.0.0.1:9100/playlists
curl -s -H "$TOKEN" -X POST 127.0.0.1:9100/playlists \
    -d '{"name":"ost","order":"shuffle","entries":[{"type":"genre","value":"Soundtrack"}]}'
curl -s -H "$TOKEN" -X PUT 127.0.0.1:9100/playlists/ost \
    -d '{"entries":[{"type":"artist","value":"HOYO-MiX"},{"type":"folder","value":"/srv/music/ost"}]}'
curl -s -H "$TOKEN" -X DELETE 127.0.0.1:9100/playlists/ost
curl -s -H "$TOKEN" 127.0.0.1:9100/library/genres     # the values that exist
```

| Method | Path | Result |
|--------|------|--------|
| `GET` | `/playlists` | every playlist, with its track count |
| `POST` | `/playlists` | `{name, order?, entries}`; `201`, or `409` if the name is taken |
| `GET` | `/playlists/<name>` | one playlist |
| `PUT` | `/playlists/<name>` | replaces `order` and `entries`; the track playing finishes first |
| `DELETE` | `/playlists/<name>` | stops the mount; `204` |
| `GET` | `/library/artists`, `/library/albums`, `/library/genres` | the values that exist, normalised and sorted |
| `GET` | `/library/tracks?q=` | tracks whose title, artist or album contains `q` |
| `GET` | `/library/roots` | the folders the library is scanned from |
| `PUT` | `/library/roots` | `{roots: [paths]}`; replaces them, and the library is rescanned at once. A path that is not a directory: `400` |
| `GET` | `/library/problems` | files the station could not play: `ref`, `reason`, `at` |
| `DELETE` | `/library/tracks/<ref>` | moves the file to the trash, stopping it first if it plays; `200` with its `id`. A zip member: `409` |
| `GET` | `/trash` | what is in the trash |
| `POST` | `/trash/<id>/restore` | puts a file back where it was; `204` |
| `POST` | `/trash/empty` | removes every file in the trash for good; `204` |
| `GET` | `/logs?q=&level=&limit=` | the newest lines of the error log, newest first |
| `GET` | `/audit?limit=` | the station's record of what it changed: roots, deletions, restores |

A playlist's name is its mount (`ost` plays on `/ost`), so it must match
`^[a-z0-9-]{1,32}$`. An entry is a selector: `artist`, `album`, `genre`
(matched without regard to case or surrounding space), `track` (a
library track's `ref`), or `folder` (a path prefix: every track under
it, and every member of a zip album in it). A track that two entries
both select plays once. Entries play in order; within an entry, tracks
sort by album, track number and title, so an album plays whole.
`order` is `sorted` or `shuffle` (whole albums shuffled, never split),
and a playlist loops forever.

Each playlist in `GET /playlists` carries `status` (`playing`, `stopped`
or `empty`), `listeners`, and `now`, the track that is playing.

**The library can be operated live.** `PUT /library/roots` mounts or
unmounts a folder without a restart; the roots are kept by the station
and `<library>` in `icecast.xml` only seeds a fresh installation. A file
is never deleted outright: `DELETE /library/tracks/<ref>` stops it if it
is playing, moves it to a trash directory beside the playlists, and
writes a line to `audit.log` first. A file in the trash can be restored
for thirty days, after which the station removes it at start. The station
handles removal and recovery. The optional [WAV importer](deploy/README.md#wav-imports)
writes only to its dedicated scan directory.

A playlist with no matching tracks has no mount: there is nothing to
play. Creating one whose tracks are already indexed mounts it at once;
deleting one closes its listeners (or hands them to a fallback, as any
mount's death does). Playlists are kept in `<dir>` and survive a restart.

`deploy/README.md` has the reverse-proxy setup for reaching the API from
another host.

## Deploy a fleet

Start with one **gateway** serving listeners and one **Console** managing
it. Add an **origin** to host sources, an **edge** to serve listeners, or
a **hybrid** to do both. A single gateway can run on its own. Adding a
peer gives listeners another way to reach a source. For failover, run a
second source on a different mount.

### Start the gateway and Console

This example uses a fresh Linux host with Docker Compose supporting `up --wait`,
Caddy and DNS for `radio.example.com`. Run the setup as an administrator
from a clean checkout at `/srv/station/source`. Keep the runtime files
one level above the checkout so credentials stay out of git and image
builds. For an existing installation, use [the maintenance procedure](#maintain-a-fleet).

1. Copy the [Compose template](deploy/docker-compose.yml) and
   [gateway XML](deploy/icecast.xml) into the runtime directory. Point
   both image builds at the checkout. These commands are for a new stack.

   ```sh
   cd /srv/station/source
   sed 's|^      context: \.\.$|      context: ./source|' deploy/docker-compose.yml > ../compose.yaml
   cp -R deploy/web ../web
   install -d -o 10001 -g 10001 ../log
   install -m 0600 -o 10001 -g 10001 deploy/icecast.xml ../icecast.xml
   cd /srv/station
   ```

2. Create a private `.env` with mode `0600`. Set `STATION_HOSTNAME`,
   `STATION_SOURCE_PASSWORD`, `STATION_ADMIN_PASSWORD`, `STATION_SESSION_SECRET`
   and `STATION_CLUSTER_COOKIE`. Generate each secret separately with
   `openssl rand -hex 32`. All peers need the same distribution cookie.
   In `icecast.xml`, set the hostname and replace **both** password
   placeholders with the corresponding values. Compose does not render XML.
   Keep the rendered file owned by UID 10001 with mode `0600`. Provide
   readable media at `/var/lib/radio/music` for the sample `/stream` broadcast.

3. Prepare the two external Docker resources, then start just the gateway
   and Console. The template also defines a separate `station-b` service.
   An unqualified `docker compose up` starts it too.

   ```sh
   docker network inspect caddy-net >/dev/null 2>&1 || docker network create caddy-net
   docker volume create station_playlists_fleet
   docker compose config --quiet
   docker compose build station console
   docker compose up -d --no-build --wait station console
   docker compose ps
   ```

4. Attach Caddy to `caddy-net` and apply the [shared-host HTTPS routes](deploy/README.md#routing-when-the-console-shares-the-stations-hostname).
   Console serves `/`, `/console/*`, `/api/*`, `/listen/*`, `/availability`
   and the player assets. Station serves `/status` and the audio mounts.
   Keep the management API private. Run one Console worker with persistent
   SQLite storage. The sample mounts it at `/srv/state`.

### Add a managed node

For dashboard-managed Linux devices, start with
[**Fleet → Connect device**](deploy/FLEET.md#connect-a-device). Prepare the
local transport profile and TLS files or use an existing isolated release.
Run the generated command, enter the invitation, then verify the device
code in Console. Select the active device in **Library** and mount a
folder the host has approved. On the same device in **Playlists**, create a
playlist with a unique name, preview the track count and save. A playlist
named `morning` broadcasts on `/morning`. Verify its owner in **Network**
and listen through the gateway. Schedule changes in **Programming**.
Leave `PLAYOUT_DIR` unset on devices that use only Console playlists.

[Maintenance tasks](deploy/FLEET.md#request-a-maintenance-task) require
separate approval on the administration host.

For manual enrollment, follow these steps.

1. Give the node a stable, resolvable `STATION_NODE_NAME` such as
   `edge@east`, its own XML and its own persistent playlists directory.
   Mnesia records the exact node name. Set `STATION_MANAGED_ROLE` to
   `origin`, `edge` or `hybrid` before boot. Leave the gateway unmanaged
   and leave `PLAYOUT_DIR` unset on a listener-only edge.
2. Configure a [bootstrap peer](#cluster) and the shared cookie. For
   [distribution over public IPs](deploy/README.md#distribution-over-public-ips),
   set `STATION_DIST_TLS_DIR` to the mounted directory containing
   `ca.pem`, `node.pem` and `node.key`. Use mutual TLS with a certificate
   per node and the same fixed `STATION_DIST_PORT` on every peer.
   Restrict that port to the intended
   peer IPs in both the host firewall and cloud security groups. Keep
   EPMD and the management API off the public network.
3. Start the managed release in isolation. For a same-host rehearsal,
   the sample `station-b` service uses `station-b@station-b` and port
   `9101`. Copy [its XML](deploy/icecast-b.xml) to `/srv/station/icecast-b.xml`,
   set the hostname, passwords and library root, and use the same file
   permissions as the gateway. Create `log-b` writable by UID 10001.
   Set `STATION_MANAGED_ROLE=edge` in `.env` and run
   `docker compose up -d --no-build --wait station-b` from `/srv/station`.
   This service only joins the internal Docker network. A public edge
   also needs an HTTPS route serving its mounts.
4. Sign in to Console and choose **Fleet → Cluster → Invite node**.
   Enter the exact name and role. The single-use invitation expires in
   15 minutes. On a Linux node with systemd, store its local admin password
   in root-owned `/etc/station-agent/admin` with mode `0600`. Run the
   [installer](deploy/FLEET.md#enroll-and-inspect) from the matching checkout
   as root. Use the node's loopback API port and enter the invitation at
   the prompt. Omit `--apply` to preview the unit.

   ```sh
   cd /srv/station/source
   python3 scripts/install-agent.py https://radio.example.com --port 9101 --apply
   systemctl is-active station-agent
   ```

5. Verify the pending identity with the node operator, then **Approve**.
   Check the heartbeat in **Fleet**, peer connection in **Cluster** and
   mount owners in **Network**. To direct new listeners to a public edge,
   set its capacity and region, add its HTTPS origin to `CONSOLE_PUBLIC_EDGES`
   and [publish a channel in Routing](deploy/FLEET.md#routing-and-live-programming).
   A channel named `fm` has the player URL `/listen/~fm`.

### Verify the deployment

```sh
base=https://radio.example.com
curl -fsS "$base/api/health"
curl -fsS "$base/status-json.xsl"
curl -fsSI "$base/stream"
```

Expect healthy containers, the intended mounts and an audio content type.
Listen through the gateway and each public edge. Check for audible content,
the correct title and a listener count change. A silent source can still
return HTTP 200. Test fallback with generated audio in a rehearsal environment.

## Maintain a fleet

| Operator task | Where to look and what to do |
| --- | --- |
| Check a node | **Fleet** shows heartbeat age, reported peers, traffic and certificate expiry when configured. Compare with the gateway's **Network** view. A missing reading is unknown. |
| Investigate an outage | **Operations** shows incidents and channel switches. Configure [audio probes and alerts](deploy/FLEET.md#monitoring) explicitly. Each probe consumes a listener slot. Without probes, `/availability` reports gateway checks alone. |
| Investigate lost membership | Check `systemctl status station-agent`, local API reachability and HTTPS access to Console. Agents renew every five seconds. After 20 seconds without a grant, a managed node disconnects peers and closes local listeners. A Console outage can trigger this across the fleet. |
| Check a broadcast | Confirm the mount owner in **Network** and the channel selection in **Routing**. A routed player may reconnect during a switch. Direct listeners rely on the source mount's Icecast fallback chain. |

### Update the agent from Fleet

An agent switch leaves the Station release and media in place. Update
Console first. For an older installation, follow the
[one-time adoption steps](deploy/FLEET.md#supervised-agent-updates).
From a trusted checkout of the desired release, stage its agent locally
on one device as root.

```sh
python3 scripts/install-agent.py https://radio.example.com --apply --stage
```

1. In **Fleet**, select the active, connected device. Compare the staged
   build with the printed SHA-256 digest. Choose **Upgrade agent**.
2. Wait for **Confirmed**. Check the current build, heartbeat, peer link,
   source ownership and playback before switching the next device.
3. Choose **Roll back agent** to restore the previous working build.
   **Restored** means the trial failed and the prior agent reported back.
   For **Unconfirmed**, check `journalctl -u station-agent` and the current
   build before retrying. A lost acknowledgement can hide a successful switch.

### Recover playback and the library

A network break or a lost origin can move an existing listener to a
configured fallback on a surviving server. A gateway restart closes its
sockets. Station Radio retries after 1, 2, 4 and 8 seconds, using the gateway
for routed retries. Other clients control their own reconnection. If retries
run out, reconnect the player and verify the selected mount. When Console
returns after lease expiry, an approved agent renews automatically. Check
the active report, peer connection and mount before sending listeners back.

For a managed library, keep the playlists directory on persistent storage.
The first scan reads the tags. Later scans and restarts walk the selected
folders and reuse unchanged file metadata from `playout-tags.cache`.
Station rebuilds a missing or damaged cache. Keep it private because it
contains paths and tags. A cold scan can delay the first broadcast.

### Update or roll back one node

1. Record the running image and configuration. Back up [Console SQLite](deploy/README.md#restore-a-console-backup),
   each node's playlists directory (including `station-removed.json`),
   media and private configuration separately. Preserve the old image.
   Review [upgrade compatibility](deploy/UPGRADES.md) before changing versions.
2. Set a timed **Maintenance** window in Fleet to exclude an edge from new
   routed traffic and mute its node alerts. Use **Drain** in Cluster on an
   edge or hybrid and wait for a fresh zero local listener count. Move
   sources serving remote listeners before stopping an origin or hybrid.
3. Replace one service at a time. For the sample stack, build from the
   chosen revision and recreate only the target service. For example,
   after preserving the old gateway image under a rollback tag, run

   ```sh
   cd /srv/station
   docker compose build station
   docker compose up -d --no-deps --no-build --wait station
   docker compose logs --tail 50 station
   ```

   The sample edge shares the gateway image. Recreate `station-b` separately
   only if you run that edge. Use compatible Console and agent builds,
   preserving credentials. The [agent switch](#update-the-agent-from-fleet)
   is a separate operation.
4. Verify the image, heartbeat, owners and audio through a serving peer.
   **Resume** the node, check direct playback and end maintenance before
   moving on. If verification fails, keep traffic away, restore the previous
   compatible image and configuration, and repeat the checks.

For digest-pinned images, follow the [rolling update guide](deploy/FLEET.md#controlled-changes).
From the checkout, preview the private inventory with
`python3 scripts/fleet-rollout.py /srv/station/inventory.json`. Use `--check`
for remote preflight and `--apply` after moving traffic and setting
`maintenance_confirmed`. A failed health check triggers a rollback attempt
on that service and stops the sequence. Include the generated
`-f station-SERVICE.image.json` after the base Compose file on later invocations.

When restoring Console, review grants, revocations and enabled schedules
before reconnecting agents. A database backup can restore an old grant.
For certificate renewal, [validate the replacement](deploy/FLEET.md#controlled-changes)
before switching it on a drained node. Verify the peer link after restart.

### Retire a node

**Revoked** describes the agent credential. **Connected** describes a live
Erlang link. Both can be true. After moving traffic and sources, use
**Fleet → Cluster → Remove node**, confirm the exact name and check
**Recent activity** and **Network**. For [permanent removal](deploy/README.md#removing-a-node),
stop the service and agent on the host, remove bootstrap entries and any
Compose service that could restart it, and withdraw network and certificate
access. Verify the peer stays absent after the next renewal and reconnect
attempt. Removing a record leaves host files and media in place.

## Cluster

`<cluster>` is a station-only element (Icecast has no equivalent): it names
the Erlang nodes this node connects to. A source that connects to one node is
served, with the same stats and admin API, on every node.

```xml
<cluster>
    <node>station@b</node>
    <node>station@c</node>
</cluster>
```

Each node needs a distinct, resolvable Erlang name and a distribution
interface reachable by its peers. Nodes must share the Erlang cookie.
Follow the [second-node guide](deploy/README.md#a-second-node) to configure
the release. A node without `<cluster>` initiates no peer connections.

Operators can invite, approve, drain and remove nodes under **Fleet →
Cluster** in Station Console. [Removing a node](deploy/README.md#removing-a-node)
disconnects it from the gateway and stops reconnect attempts. Retiring
the host and withdrawing network access are separate steps.

Shared across the cluster: the mount list (a listener, a fallback chain or an
admin call on any node finds a mount wherever its source connected); each
mount's statistics, which the source's node owns and publishes to the others;
and each mount's settings from the `<mount>` block where the source connected
(fallback, limits, intro, public) - they travel with the mount, so a fallback
written once holds on every node, including after that node is lost. Passwords
and authenticator blocks never leave the node they are configured on. A node's
own `<mount>` block still wins for its own mounts.

Per node: `<hostname>`, logs, and YP listing (only the source's node lists a
mount, so the directory has one entry with one listener count).

When a source's node is lost, listeners on other nodes follow the fallback
chain the mount carried with it. There is no replication of a mount's audio:
Icecast promises a listener the fallback chain on source loss, and a cluster
does not promise more.

Examples use `radio.example.com`; do not commit operator hostnames.
