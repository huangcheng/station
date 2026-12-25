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

Two more services run beside the station: the **console**, a web UI for
what is on air and for the station's playlists, library and files, and
**Jaeger**, which shows the traces of what the console does.

```bash
docker compose up -d            # builds the console image as well
```

Jaeger's UI is reached on `jaeger.<hostname>`, routed to `jaeger:16686`.
Its port is not published on the host. Jaeger has no sign-in of its own
and shows every request the console made, so the proxy asks for a
password in front of it:

```
jaeger.example.com {
	basic_auth {
		jaeger <caddy hash-password of the password>
	}
	reverse_proxy jaeger:16686
}
```

Make the hash with `docker exec caddy caddy hash-password --plaintext`,
and keep the password out of the repository. The hostname needs a DNS
A record before the proxy can get its certificate. Put both behind the same access control as the station's
admin pages: the console holds the admin password, and Jaeger shows
every request the console made.

A request in the console is one trace in Jaeger: the request itself, and
under it the call the console made to the station, with the station's
path and status. Nothing is traced when `OTEL_EXPORTER_OTLP_ENDPOINT` is
unset, and the console runs fully without it.

### Routing when the console shares the station's hostname

The console can live on the station's own hostname, with the Icecast
status page moved to `/status`. The console owns a **fixed** set of
paths, so those are routed to it by name, and everything else falls to
the station: the stream, the admin API, and every playlist's mount,
whose name is the operator's to choose.

```
station.example.com {
	handle /api/*         { reverse_proxy console:8200 }
	handle /assets/*      { reverse_proxy console:8200 }
	handle /login         { reverse_proxy console:8200 }
	handle /playlists     { reverse_proxy console:8200 }
	handle /playlists/*   { reverse_proxy console:8200 }
	handle /library       { reverse_proxy console:8200 }
	handle /logs          { reverse_proxy console:8200 }
	handle /maintenance   { reverse_proxy console:8200 }
	handle /favicon.svg   { reverse_proxy console:8200 }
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
