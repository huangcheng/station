# Fleet runbook

Station still runs on one node. Use one Console worker with a persistent
`CONSOLE_DATABASE` and a private management connection to the gateway.
Install the matching release, Console and agent versions together. A
gateway running an older version cannot report mount visibility. Routed
channels stay unavailable until that observation is present.

Keep [the reverse proxy paths](README.md#routing-when-the-console-shares-the-stations-hostname)
in sync. The Console serves `/availability`, `/radio-sw.js`,
`/radio.webmanifest`, `/listen/*`, the frontend assets and `/api/*`.
The station serves `/status`, `/status-json.xsl` and the actual mounts.
Use a different path for each mount and Console resource.

## Enroll and inspect

1. Provision the station host and its [distribution transport](README.md#distribution-over-public-ips).
   Keep the management API on loopback. Set the managed role before boot.
2. In **Fleet → Cluster**, invite the exact Erlang name and role. On
   Linux with systemd, put the local management password in the root-owned
   mode 0600 file `/etc/station-agent/admin`. Copy the installer and
   `station-edge.py` together. Run the following on that node as root.

   ```sh
   python3 scripts/install-agent.py https://radio.example.com --port 9101 --apply
   ```

   Without `--apply`, this prints the proposed unit. The installation
   prompts for the single-use invitation, enrolls the isolated release
   and starts an unprivileged service with systemd credentials. It
   refuses to overwrite an existing installation. For other platforms
   follow [manual enrollment](README.md#managed-cluster-nodes).
3. Verify the pending identity and role independently and approve. In
   **Fleet**, select a node. Compare observed gateway connectivity with
   the peers reported by the agent. Set a label, region, description and a
   listener capacity. A display name does not change the Erlang name.
4. For maintenance, first exclude the edge from new routed connections
   with a time-limited window. Then drain in **Cluster** and wait for
   zero local listeners. Move its sources too if remote listeners use them.
   Maintenance mutes that node's incident notifications. Direct connections
   still require a drain. Resume and end maintenance after verification.
   See [removal](README.md#removing-a-node) for permanent retirement.

CPU and network rates use deltas from Linux host counters, including
other workloads. Memory and uptime describe the Erlang VM. Round trip
measures the preceding agent HTTPS renewal. It is independent of listener
latency. Unknown and stale values display as dashes. Agent history is
retained for 24 hours and the graph shows up to 120 reports. Set
`STATION_PUBLIC_CERT` on the agent to a readable public certificate to
report expiry. Keep private keys outside the agent.

## Monitoring

Use the Console environment to configure probes for selected mounts.
For example, the following settings run independent three-second FFmpeg
checks in the background. Use the actual primary and standby mount paths
as keys for routing decisions.

```sh
CONSOLE_AUDIO_PROBES='{"/main":"http://station:8000/main","/reserve":"http://station:8000/reserve"}'
CONSOLE_POLL_SECONDS=30
CONSOLE_FAILURES=2
CONSOLE_SILENCE_DB=-55
```

The Console image includes FFmpeg. Install it separately for local use.
Each probe opens a real listener, which can affect counts and capacity.
The worker runs up to two probes concurrently with a 12-second deadline,
then waits the configured interval. It records a stall, decoder failure,
offline response or low RMS level. A stream that redirects to a working
fallback can pass the audio check. Mount presence is checked separately.

**Operations** shows the latest checks, 24-hour listener sample
statistics, incidents and channel changes. Gateway samples are taken
about every 30 seconds. Listener hours average each pair of known counts
from the same gateway up to 45 seconds apart and weight them by elapsed
time. Check the observed duration alongside this estimate. Missing samples
and gateway changes break coverage. Incidents open after consecutive failures and
resolve on the first healthy check. Configure one or more destinations
privately via the service environment.

| Transport | Settings |
| --- | --- |
| HTTPS JSON POST | `CONSOLE_WEBHOOK` |
| Telegram | `CONSOLE_TELEGRAM_TOKEN`, `CONSOLE_TELEGRAM_CHAT` |
| SMTP with implicit TLS on 465 | `CONSOLE_SMTP_HOST`, `CONSOLE_SMTP_USER`, `CONSOLE_SMTP_PASSWORD`, `CONSOLE_ALERT_TO` |

Delivery is attempted once per transition. The result in Operations is
the latest attempt. Failed deliveries require operator attention.
Notifications may contain node and mount names. Only configure approved
destinations. The public `/availability` view aggregates gateway and audio
checks into seven rolling 24-hour windows. Unknown intervals have no
sample. It does not publish fleet names, URLs or incidents. Closed
incidents expire after 90 days. A separate external monitor is needed to
detect loss of the Console itself.

## Routing and live programming

1. Start two independent public sources such as `/main` and `/reserve`.
   Configure Icecast fallback separately for direct listeners. Use
   distinct mount names across hosts, including during a network split.
2. In **Routing** create channel `fm` with its public name, primary
   mount and optional standby. Enable publication and confirm. Share
   `/listen/~fm` for Station Radio or `/api/tune/fm` for clients that
   follow HTTP redirects. The latter chooses a destination on connection.
3. Set a live DJ mount and a start and end in browser local time. A
   connected live source takes priority during that window. The primary
   resumes after the window or if the DJ source disappears. The standby
   is selected when neither is available. Set a permanent reserve mount
   to an emergency program if needed. Verify the result in **Operations**.

The recovery preview excludes every source on the selected owner and
repeats the routing decision with the other known sources. It assumes the
gateway remains reachable. It changes no routes or existing connections.

Hidden mounts, ambiguous owners and mounts with open audio incidents
are excluded. With no eligible source the tune endpoint returns HTTP 503.
The gateway is sampled about every five seconds. Cached selections expire
after 90 seconds without an update. The web player also polls every five
seconds and reconnects when the selected mount changes. This can introduce
an audible gap. Other clients already on a direct mount follow Icecast
fallback settings. No cross-host election, sample synchronization or
shared stream buffer is involved.

To distribute new connections, configure explicitly public HTTPS origins
serving the same mount paths. The example uses a short node name.

```sh
CONSOLE_PUBLIC_EDGES='{"edge@east":"https://east.radio.example.com"}'
```

Only connected, active, fresh managed edges and hybrids with a positive
capacity, available slots and the selected mount are eligible. Selection
prefers the requested region, lower occupancy and then lower agent
round-trip time. A listener can opt into comparing response times to the
public status pages. This requires CORS on those public status resources
and contacts up to twelve configured origins without credentials. The
browser stores the fastest region for the next listen. No location
permission is needed. A failed routed start retries through the gateway.
Capacity is a routing preference based on recent samples. Enforce hard
limits on each station.

## Automation and standby media

Use **Playlists → Programming** to edit the daily template and weekday
replacements. **Preview 24 hours** checks up to 12 slots, starting with the
current selection, without saving. Each slot can set `"order": "shuffle"`
or `"order": "sorted"`. Omit the property to keep the current order.
Times are local to the selected schedule time zone. Saving an enabled
schedule affects every listener on its playlist at track boundaries. The
advanced JSON editor uses the same draft. The scheduler preserves the
current program when preview finds no playable entries. Shuffled playout
keeps albums intact and prefers a different artist at an album boundary
when tags and alternatives permit.

For a normalized, crossfaded program with recorded announcements and IDs,
render a new FLAC and select it in a scheduled track slot.

```sh
python3 scripts/render-program.py first.wav second.wav third.wav \
    --announcement news.wav --station-id ident.wav --every 2 \
    --fade 1 --title "Morning program" --output morning.flac
```

For separate live playlist tracks, set `PLAYOUT_CROSSFADE_MS=500` to
overlap adjacent decoder outputs and `PLAYOUT_NORMALIZE=1` for FFmpeg
dynamic normalization on the continuous encoder. Both default to zero.
The fade accepts 0–2000 ms. Enable it only with an FFmpeg build supporting
`-readrate_initial_burst`. Dynamic normalization adds processing delay.
This version changes encoder state and requires a fresh release install.
When the queue is empty the encoder releases the ending after 300 ms.
If the next decoder starts, the encoder allows up to 1.5 seconds for
its first audio block before releasing the ending and returning to silence.
The offline renderer is useful for
a fixed, reproducible program with integrated loudness targeting.

To stage media, mount a shared volume accessible to the standby. Use
a new version directory and a stable source tree. The dry run checks
capacity. Add `--apply` to copy and verify each file before publication.

```sh
python3 scripts/publish-library.py /srv/approved /srv/shared/edition-01
```

Configure the new version as a library root on the standby after verifying
the manifest. Keep the old library available for rollback. To mirror a
playlist, set `CONSOLE_PLAYLIST_MIRRORS='{"origin@east":"main"}'` in
Console and `STATION_STANDBY_PLAYLIST=reserve` in that node's agent
environment. Create the target playlist first. Only approved origins
and hybrids with a recent heartbeat can retrieve their assigned
selection. Every 30 seconds the agent compares the order and portable
album, genre or artist selectors. It previews locally and refuses empty
replacements. Folder and track references stay on their original host.
Only use a dedicated standby playlist. A local edit to it can be
overwritten on renewal. No music is transferred by the agent.

## Listener features

Install Station Radio from a supporting browser over HTTPS. Offline
navigation offers a retry and never caches streams, Console pages or
credentials. The player stores volume, favorites, the six most recent
titles and region in browser storage. A sleep timer stops playback
in the current page. A suspended browser may delay timer execution.
The 3D view offers three room finishes, lighting previews and opt-in solar
lighting. Audio meters require available Web Audio analysis. Routed
cross-origin streams use native playback. Supported browsers offer a native
playback device chooser. Upcoming public programs offer calendar downloads
with a five-minute reminder and a link to tune in. The event uses the
published start time. Actual audio changes at a track boundary.

To add cover art for a published channel, place an approved image such
as `fm.webp` in `CONSOLE_ARTWORK_DIR` (Compose defaults to
`/srv/state/artwork`). Use a dedicated public directory. Files named
after channel IDs are public, including when the corresponding channel
is offline. JPEG, PNG and WebP files up to 4 MB are accepted. The player
and studio wall use that channel image.

## Controlled changes

Use an inventory kept outside git. The rollout assumes one Compose file
per target, an existing health check and a pre-staged image digest. An
example inventory entry follows.

```json
[{"host":"east","directory":"/srv/radio","compose":"compose.yaml","service":"edge",
  "image":"station@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "maintenance_confirmed":false}]
```

Preview with `python3 scripts/fleet-rollout.py inventory.json`. Add
`--check` for read-only SSH health and image checks. After moving traffic,
set the maintenance acknowledgment and use `--apply` for one service
at a time. Run a single rollout at a time. Each step saves the old image
under a rollback tag, starts only the requested service, checks health
and verifies the actual image ID. On failure it attempts to restore that
service and stops the sequence. Hosts completed earlier keep the new
image. If connectivity is lost, verify the host manually. Future Compose
commands must include the generated `-f station-SERVICE.image.json`
after the base file. This workflow assumes compatible persistent data.
Back up the database and media before a migration. Check the listener
experience after each stage. A container health check alone cannot do so.

For certificate renewal, mount a parent directory with versioned sibling
directories and a relative `current` symlink. Set `STATION_DIST_TLS_DIR`
to the mounted `current` path. Place an issued `node.pem`, private
`node.key` and unchanged `ca.pem` in the next version. Run
`python3 scripts/rotate-certificate.py /srv/tls v2 east` on the host.
It verifies the key pair, host name, CA and client/server purposes.
Add `--apply` to switch the symlink after draining. Restart and verify
the release before resuming traffic. Keep the previous version. CA
replacement and certificate issuance remain separate operator procedures.
