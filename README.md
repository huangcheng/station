# station

An Icecast 2 streaming server in Erlang/OTP. Implements the Icecast 2.4.1
documentation: source clients push `SOURCE`/`PUT` into mountpoints, the server
fans the stream out to listeners, and `/admin/*`, relaying, listener
authentication, YP directory listing and the web status pages are all provided.

See `docs/design.md` for the design and `docs/superpowers/plans/` for the
implementation plans.

## Requirements

- Erlang/OTP 27 or newer
- rebar3

No other dependencies. `ffmpeg` is only needed to try a real source.

## Build

```bash
rebar3 compile
rebar3 eunit
rebar3 xref
rebar3 as prod release
```

## Run

```bash
rebar3 shell
```

The server reads `config/icecast.xml`. Override with `ICE_CONFIG=/path/to/icecast.xml`.

```bash
curl -s -u admin:hackme http://127.0.0.1:8000/admin/stats
```

Examples use `radio.example.com`; do not commit operator hostnames.
