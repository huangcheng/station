# station — an Icecast 2 server in Erlang/OTP

## Intent

A brand-new Icecast 2 server that implements everything in the Icecast 2.4.1
documentation (<https://www.icecast.org/docs/icecast-trunk/>). The server is
dumb: audio arrives via `SOURCE` / `PUT` from source clients or relays, and the
server fans it out to listeners. There is no playlist, no library, and no
ffmpeg inside the server.

## Goals

- Every feature in the nine documentation sections: basic setup, config file,
  server statistics, authentication, relaying, YP directories, admin interface.
- Drop-in for an existing `icecast.xml`.
- Zero OTP dependencies (`xmerl`, `inets`, `ssl`, `crypto` ship with OTP 27+).
- Erlang/OTP 27 or newer; four-space indent; `-spec` on exports; English
  user-visible strings.

## Non-goals

- A built-in playlist. A playlist is a source client's job and belongs in a
  separate process that `SOURCE`s into this server.
- Win32.
- HLS.
- A dashboard or any web UI beyond what Icecast itself ships.

## Two governing principles

1. **Obey the spec.** The Icecast 2.4.x documentation, and where it is silent
   the Icecast 2.4.4 source, define the wire behaviour. A client that works
   against real Icecast must work here unchanged. See `AGENTS.md`.
2. **Leverage Erlang/OTP.** Mounts are addressable from any node in the
   cluster; listeners on other nodes receive audio as Erlang messages; a
   listener's fallback chain may name a mount on another node; state
   survives process crashes; every `gen_server` supports hot upgrade. HTTP
   relay remains for peers outside the cluster. Cross-node audio crosses
   the wire twice (source to the mount's node, then to each listener's
   node), so a LAN cluster is the intended deployment.

## Anti-goals

- A config format that is not `icecast.xml`.
- Behaviour that only works with one specific source client.
- Any path by which audio enters a mount other than a source connection.

## Approaches considered

1. **Fresh OTP project, `icecast.xml` via `xmerl`, HTML rendered directly.**
   Picked. Faithful to the documentation, existing configs load, no deps.
2. **Fork `radio/station` and strip the playlist.** Rejected: leaves seven
   deleted modules' scaffolding and a `sys.config` that fights the XML.
3. **Keep the playlist as an optional built-in source.** Rejected: the request
   was a brand-new server.

## Module layout

```
station/
  rebar.config            releases station (core + extensions) and the core alone; no deps
  apps/ice/               the core: Icecast 2.4.4, and nothing else
  config/icecast.xml      the sample config, Icecast-shaped
  src/
    ice_hooks             the one extension point; every hook has an Icecast default
    ice_app, ice_sup
    ice_config            parses icecast.xml; re-read on SIGHUP
    ice_listener          N listen sockets (bind, TLS, shoutcast port+1),
                          IP allow/deny, client and header limits
    ice_client            one process per TCP connection; owns the socket,
                          counters, timeouts
    ice_source            SOURCE / PUT / Shoutcast handshake; ice-* headers
                          become mount stats
    ice_mount             source state: ring buffer (burst), queue-size,
                          max-listeners, max-listener-duration, intro,
                          fallback chain, dump-file, public/YP flags
    ice_listener_conn     per-listener ICY framing (mp3-metadata-interval,
                          charset), slow-listener eviction
    ice_relay             master-slave and specific mount, on-demand,
                          Shoutcast metadata
    ice_auth              htpasswd and URL auth (listener_add / listener_remove,
                          mount_add / mount_remove, stream_auth)
    ice_admin             /admin/*: stats, listmounts, listclients,
                          moveclients, killclient, killsource, fallbacks,
                          metadata; basic auth with admin or mount credentials
    ice_stats             counters and the per-source stats tree (<icestats>)
    ice_yp                <directory> add / touch / remove
    ice_web               fileserve, .m3u, aliases, status.xsl,
                          status-json.xsl, auth.xsl, admin XSL pages
    ice_log               error.log / access.log / playlist.log,
                          logsize / logarchive, reopen on HUP
  apps/ice_ext/           station-only features, hooked in through ice_hooks
    ice_cluster           peers, pg scope, the mount replay between nodes
    ice_cluster_registry  peer mounts and the settings they carried
    ice_cluster_hooks     the cluster's answers to the core's hooks
```

The split is `docs/adr/0001-core-and-extensions-are-separate-apps.md`.

## Behaviour

### Sources

- `SOURCE /mount ICE/1.0`, `PUT /mount HTTP/1.1`, and the Shoutcast protocol
  on `shoutcast-mount` ports (and port+1) are accepted.
- The `Authorization` header is checked against the mount's `username` /
  `password`, the `source-password`, the `relay` credentials, or the URL
  `stream_auth` authenticator.
- `ice-*` request headers become the mount's initial stats. Later song titles
  arrive through `/admin/metadata` or the Shoutcast in-band metadata.
- A source that sends nothing for `source-timeout` seconds is dropped.
- The mount exists only while its source is connected.

### Listeners

- `GET /mount` serves the stream. `.m3u` serves a one-line playlist.
- `Icy-MetaData: 1` enables in-band `StreamTitle` framing at
  `mp3-metadata-interval`.
- New listeners receive `burst-size` bytes from the mount's ring buffer before
  the live edge, unless `intro` is set, in which case the intro file is sent
  first.
- A listener whose queue exceeds `queue-size` is removed as a slow listener.
- `max-listeners`, `max-listener-duration`, listener authentication
  (`htpasswd` or `url`), and `charset` apply per mount.
- Fallback: on source loss, or on connect with no source, listeners move to
  `fallback-mount`, cascading through multi-level fallbacks. A fallback may be
  a file in `webroot`, which repeats until the listener leaves or a source
  returns with `fallback-override`. `fallback-when-full` moves new listeners
  to the fallback when the mount is full.

### Admin

- Mount-specific functions accept the admin credentials or the mount's own;
  general functions require the admin credentials.
- `/admin/stats`, `listmounts`, `listclients`, `moveclients`, `killclient`,
  `killsource`, `fallbacks`, `metadata` are all served as raw XML; the `.xsl`
  variants render the same data as HTML.

### Relaying

- Master-slave: poll the master's mount list every `master-update-interval`
  with the `relay` credentials and mirror every non-hidden mount.
- Specific mount: pull one remote mount and serve it as `local-mount`.
- `on-demand` starts the pull on the first listener and stops it when the last
  leaves.
- Shoutcast relays honour `relay-shoutcast-metadata`.

### YP

- Only mounts with `public=1` are listed. Each `<directory>` receives
  `action=add`, then periodic `action=touch`, then `action=remove`.
- The listen URL is built from `hostname` and the first listen socket.

### Config

- `icecast.xml` with every element in the documentation's config page and the
  documented defaults. Unknown elements log a warning and are ignored.
- `<limits>`, `<directory>`, `<listen-socket>`, `<http-headers>`, `<mount>`,
  `<paths>`, `<logging>`, `<security>`, master relay settings, `<relay>`,
  `<alias>`, `allow-ip` / `deny-ip`, `on-connect` / `on-disconnect`.
- SIGHUP re-reads the config and reopens the logs.

## Testing

Distribution behaviour is tested with two nodes in one VM.

`rebar3 eunit` drives the real wire protocol with a test-owned `SOURCE` client
written in Erlang. No ffmpeg, no media files. Coverage: handshake and auth,
metadata, burst and ICY framing, fallback, listener limits, admin functions,
relay, YP, stats, config reload.

## Left to the builder

- Ring-buffer sizing relative to `burst-size` and `queue-size`.
- HTTP request parsing (`erlang:decode_packet` as in `radio/`).
- The exact HTML of the XSLT pages.
- TLS certificate loading.
- PID file handling.
