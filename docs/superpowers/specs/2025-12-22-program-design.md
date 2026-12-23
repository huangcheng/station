# program — design

> Note: the application was renamed from `program` to `playout` after it went to production.
> The design and the plan keep the name they were written with.


## Intent

Watch a directory of music files, including ZIP albums, and broadcast it
as one continuous stream into the server. The server sees an ordinary
source client: `program` opens a real `SOURCE` connection and pushes
MP3, exactly as ffmpeg, butt or Mixxx would. Nothing in `apps/ice` knows
`program` exists.

This is the `radio` project's library feature, rebuilt as a source
client for the Icecast core. It is a separate OTP application,
`apps/program`, because the core's design forbids a built-in playlist
(`docs/design.md`, Non-goals) and because a source client is the only
way audio may enter a mount.

## Why

A station with one source per mount needs something to feed a mount
when no human is live. The directory is the operator's record of what
should air; `program` turns it into a stream and keeps it going
unattended, picking up files as they appear.

## Goals

- Watch a directory (recursively) for audio files and `.zip` albums;
  start playing without a restart when files arrive.
- Play head-to-tail in a deterministic order (sorted), or shuffled;
  move to the next track when one ends or fails.
- Decode every format ffmpeg can read; re-encode to one continuous MP3
  stream so listeners hear no seam between tracks of different formats,
  sample rates or channel counts.
- Push the stream as a `SOURCE` client to the server; reconnect and
  resume after the server restarts or the connection drops.
- Report what is playing and what is queued, and accept skip, through a
  small local-only HTTP API.
- Set the mount's title (`StreamTitle`) from each track's tags.
- Keep working when the directory is empty: the mount stays down until
  a file arrives, then comes up.

## Non-goals

- Serving listeners. That is the server's job.
- Named playlists, scheduling, crossfades, replay-gain, live DJ
  takeover. Any of these can be added later behind the same API.
- Remote storage (WebDAV). Local directory only.
- Any change to `apps/ice`. `program` uses no hook; it is a client.
- HLS, video.

## Anti-goals

- Audio entering the server by any path other than a source connection.
- Blocking the audio path on directory scans, tag reads or the API.
- An unbounded extraction cache for ZIP members filling the disk.

## Constraints

- Erlang/OTP 27+, `rebar3`, no external deps. `ffmpeg` on `PATH`
  (with `libmp3lame`); the app fails to start with a clear error
  otherwise.
- Audio stays outside the repository (`AGENTS.md`).
- Examples use `radio.example.com`; no operator hostnames in git.
- The stream must be byte-identical in shape to what a real encoder
  client sends: `HTTP/1.1 200`-style `SOURCE` handshake, `ice-*`
  headers, MP3 frames. A listener must not be able to tell `program`
  from ffmpeg.

## Approaches considered

1. **A built-in source inside the core** (`ice_hooks` "internal source").
   Rejected: it adds a second way for audio to enter a mount, which the
   design lists as an anti-goal, and it cannot be proven on the wire.
2. **An in-process push into `ice_mount`**, no socket. Rejected for the
   same reason, and because a fault in the feature could take a mount
   or the node with it.
3. **A source client over loopback.** Chosen. The core is untouched;
   the cluster replicates the mount like any other; the e2e check can
   watch the bytes; and `program` would work against a real Icecast.

## The design

### Shape

```
directory ──scan──▶ queue ──▶ decoder ──PCM──▶ encoder ──MP3──▶ source client ──▶ server mount
 (watcher)          (sorted /       (ffmpeg,      (ffmpeg,        (SOURCE /
                     shuffled)      per track)    continuous)      reconnect)
```

Five processes under one supervisor, each one responsibility:

| Module | Responsibility |
|---|---|
| `program_scanner` | Polls the directory (interval from config), lists audio files and ZIP members, reports the sorted catalog to the queue. Never blocks anyone: it is the only process that touches the filesystem tree. |
| `program_zip` | Lists an album's members and extracts one member to a cache file with a hard byte cap (zip-bomb guard). Purges cache files no track is using. |
| `program_queue` | Holds the catalog and the play order (sorted or shuffled). Answers "what is playing / what is next", takes skip. |
| `program_decoder` | One short-lived process per track: opens ffmpeg on the file (or extracted member) and clocks out PCM at real-time rate; closes when the track ends or on skip. |
| `program_encoder` | One continuous ffmpeg encoding PCM to MP3 for the life of the mount; it outlives tracks so the stream never has a seam. |
| `program_source` | Owns the `SOURCE` connection: handshake, reconnect with backoff, pushes the encoder's output. |

### The stream

- Decoder: `ffmpeg -re -i <file> -map 0:a:0 -f s16le -ar 44100 -ac 2
  pipe:1`. `-re` paces the track in real time; a 50 ms tick reads
  `pcm_bytes_per_sec * 50 / 1000` bytes so the encoder is fed evenly.
- Encoder: `ffmpeg -probesize 32 -analyzeduration 0 -f s16le -ar 44100
  -ac 2 -i pipe:0 -f mp3 -c:a libmp3lame -b:a <bitrate> -reservoir 0
  -write_xing 0 -id3v2_version 0 pipe:1`. No bit reservoir and no Xing
  header mean a listener can start at any frame — the property a live
  stream needs, which the `radio` project established.
- Source client: `SOURCE <mount> ICE/1.0` with `Authorization: Basic
  source:<password>`, `Content-Type: audio/mpeg`, `ice-name`, `ice-genre`,
  `ice-description`, `ice-url`, `ice-public`, `bitrate`, and the
  current track's title as `ice-title` so the very first listener sees
  it. Later title changes go through the server's `/admin/metadata`
  (the same call any source client's controller makes), authenticated
  with the mount's own source credentials, which the core accepts for
  mount-specific commands — so listeners see `StreamTitle` without a
  reconnect and `program` needs no extra secret.
- Pacing and the mount's `source-timeout`: the server drops a source
  that sends nothing for `source-timeout` (default 10 s). The encoder
  emits continuously, so the connection stays alive between tracks.
  When the queue is empty the encoder is fed silence (zero PCM), so the
  mount stays up rather than flapping. *Ruling needed:* silence vs
  letting the mount drop when the directory empties (see Open
  questions).

### Reconnect

The source client reconnects with backoff (1, 2, 4, … capped at 30 s)
whenever the socket closes. On reconnect it resumes from wherever the
encoder is; listeners that stayed get the fallback→back behaviour the
core already defines. The encoder is **not** restarted on reconnect, so
the audio does not restart from the top of a track.

### Configuration

`program` reads its own environment (not `icecast.xml`, which is the
Icecast config and must stay Icecast-shaped):

| Env | Default | Meaning |
|---|---|---|
| `PROGRAM_DIR` | — (required) | the directory to watch |
| `PROGRAM_URL` | `http://127.0.0.1:8000` | the server to push to |
| `PROGRAM_MOUNT` | `/program` | the mount |
| `PROGRAM_PASSWORD` | — (required) | the source password |
| `PROGRAM_BITRATE` | `192` | MP3 bitrate, kbps |
| `PROGRAM_ORDER` | `sorted` | `sorted` or `shuffle` |
| `PROGRAM_SCAN_MS` | `5000` | directory poll interval |
| `PROGRAM_NAME` | `program` | `ice-name` |
| `PROGRAM_API_PORT` | `0` | local control API port (0 = random; bound to loopback) |

A `sys.config` may set the same keys under the `program` application.

### Control API

Loopback-only HTTP, JSON in and out:

| Route | Effect |
|---|---|
| `GET /now` | `{mount, title, file, elapsed_s, queue_len}` |
| `GET /queue` | the upcoming files |
| `POST /skip` | end the current track now |

No authentication: loopback only, and it controls a source, not the
server. The server's admin API stays the only way to reach the mount.

### Faults

- A file that fails to decode is logged and skipped; after three
  consecutive failures the queue pauses for the scan interval, then
  retries the catalog, so a directory of broken files cannot spin.
- `ffmpeg` missing at startup: the app refuses to start with a clear
  log line.
- The directory disappearing: the scanner logs once per disappearance
  and keeps polling; it does not crash.
- A ZIP member exceeding the extraction cap is skipped and logged.

## Testing

Wire-level, like the core: `program` is started with a temp directory
of generated audio (a sine wave written as FLAC by ffmpeg, and a ZIP of
two such files), pointed at a test-owned station. Tests open a listener
socket on the station and assert on bytes:

1. A directory with one file: the mount comes up, the listener receives
   MP3 with `icy-name`, and `StreamTitle` is the file's title.
2. A ZIP album: its members play in order, each setting the title.
3. A file added after start: it is picked up within one scan interval
   and played.
4. `POST /skip`: the title changes to the next track within a second.
5. The station restarts: `program` reconnects and the mount returns
   without `program` restarting.
6. An empty directory: the mount is up (silence) — or down, per the
   ruling — and a file added later plays.

The e2e script gains a check that `program` streaming a real FLAC
folder is heard on a listener on another cluster node.

## Settled by the builder check

- Title updates use `/admin/metadata` with the mount's own source
  credentials, which `ice_admin` accepts for mount-specific commands;
  no admin password in `program`.
- The handshake carries the first track's title as `ice-title`, so the
  title is right from the first byte rather than after the first
  metadata call.
- "Silence keeps the mount up" means real zero PCM through the encoder,
  so the core's `source-timeout` (10 s) is never reached.

## Open questions (need the operator's answer)

1. **When the directory is empty or every file has failed**, should the
   mount stay up with silence, or drop until a file arrives? Silence
   keeps listeners connected and the cluster's stats stable; dropping
   is what a real encoder does when it has nothing to send.
2. **Shuffle scope**: a fresh shuffle of the whole catalog each time it
   is exhausted (so nothing repeats until everything has played), or a
   uniform random pick each track (simpler, may repeat)?
