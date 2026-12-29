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
[Clustering](#cluster) · [Roadmap](ROADMAP.md)

## Roadmap

**Station Console** is the authenticated workspace for managing playlists,
the library, logs and broadcasts. **Station Radio** is the public
player at `/`, with an optional 3D broadcast studio. Listening and
station administration have different permissions.

Use **System → Cluster** at `/console/cluster` to inspect connections and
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

See the [implementation checklist](docs/superpowers/plans/2026-12-29-station-platform.md) for current limits and remaining work.
The [full roadmap](ROADMAP.md) describes how to verify each goal. Some
capabilities already exist, including [playlists](#playlists) and
[cross-node listening](#cluster).

## Requirements

- Erlang/OTP 27 or newer
- rebar3
- `ffmpeg` only to try a real source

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
The core does not know it exists; a release without `playout` is a plain
Icecast server, and a mount from `playout` is replicated across a cluster
like any other.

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
pushing its own `SOURCE` into the server; the core does not know any of
this exists, and a playlist's mount is replicated across a cluster like
any other.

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

Operators can invite, approve, drain and remove nodes under **System →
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
