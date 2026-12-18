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

## Build and test

```bash
rebar3 compile
rebar3 eunit          # wire-level suite: real sockets, test-owned sources
rebar3 xref
rebar3 as prod release
```

## Run

```bash
rebar3 shell          # reads config/icecast.xml
```

or the release:

```bash
_build/prod/rel/station/bin/station foreground
```

Override the config with `ICE_CONFIG=/path/to/icecast.xml`. Edit
`config/icecast.xml` for the listen port, passwords, webroot and logdir.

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

Examples use `radio.example.com`; do not commit operator hostnames.
