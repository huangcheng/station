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

## Check

```bash
curl -sS -o /dev/null -w '%{http_code}\n' https://radio.example.com/status.xsl
curl -sS https://radio.example.com/status-json.xsl | jq '.icestats.source | {mount, listeners, server_name, title}'
curl -sS -D - --max-time 3 https://radio.example.com/stream -o /tmp/x.mp3 && file /tmp/x.mp3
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
