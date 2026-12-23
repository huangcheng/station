# station

An Icecast 2 streaming server in Erlang/OTP. It implements the Icecast 2.4
documentation (<https://www.icecast.org/docs/icecast-trunk/>): source clients
push `SOURCE`, `PUT` or Shoutcast into mountpoints, the server fans the stream
out to listeners with ICY metadata, and the admin API, listener and source
authentication, relaying, fallback, YP directory listing and the web status
pages are all provided. Where the documentation is silent the Icecast 2.4.4
source is followed.

See `AGENTS.md` for the project's two principles and conventions, and
`docs/design.md` for the design.

## Requirements

- Erlang/OTP 27 or newer
- rebar3
- `ffmpeg` only to try a real source

No other dependencies.

## Layout

Three applications in one repository (`docs/adr/0001-core-and-extensions-are-separate-apps.md`):

- `apps/ice/` — the Icecast 2.4.4 server, and nothing else. Complete on its own.
- `apps/ice_ext/` — station-only features, hooked into the core through `ice_hooks`.
  Today the cluster. A release without it is a plain Icecast server.
- `apps/playout/` — a source client that streams a music directory into the
  server. It touches the core nowhere: it opens a `SOURCE` connection.

## Build and test

```bash
rebar3 compile
rebar3 eunit          # wire-level suite: real sockets, test-owned sources
rebar3 xref
rebar3 as prod release   # station: the core and the extensions
rebar3 as core release   # the core alone: an Icecast server with no station-only feature
scripts/e2e-cluster.sh   # two real release processes, ffmpeg sources, cluster
```

`scripts/e2e-cluster.sh` boots two copies of the release with distinct node
names and checks the cluster from the outside: a real source on one node, a
listener on the other, stats agreement, and a fallback that exists only in
the source node's config. It needs `ffmpeg` and `curl`.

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

## Cluster

`<cluster>` is a station-only element (Icecast has no equivalent): it names
the Erlang nodes this node connects to. A source that connects to one node is
served, with the same stats and admin API, on every node.

```xml
<cluster>
    <node>b.radio.example.com</node>
    <node>c.radio.example.com</node>
</cluster>
```

Each node lists its own peers. The node must be named (`-name`/`-sname`; the
release's `vm.args` uses `-sname station@localhost`) and its distribution must
be allowed to reach them: `vm.args` pins `inet_dist_use_interface` to the
loopback address, so a multi-host cluster changes that line. Nodes must share
the Erlang cookie. A node without `<cluster>` connects to nothing and behaves
as a single server.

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
