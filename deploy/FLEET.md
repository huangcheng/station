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

## Connect a device

Use **Fleet → Connect device** for Linux with systemd credentials, Python 3,
curl, sha256sum and sudo. The command installs the agent on a prepared host.
It can also start a new Docker release using a local profile. Use one Console
worker and persistent storage. Keep the worker reachable by HTTPS from the
device. Forward `/api/edge/*` to Console with the Authorization header intact,
no caching, and enough time for a three-second poll. Allow request bodies
up to 10 MiB for library reports. Only trust the Console you administer,
as it supplies both the installer and its checksum.

Prepare **one** of these configurations before creating the invitation.

- **Existing managed release** — start isolated, listening for management
  on loopback port 9101. Store its admin password in root-owned
  `/etc/station-agent/admin` with mode 0600. The command asks which absolute
  paths inside the release may be mounted. Separate them with spaces.
  Use simple paths without whitespace. A blank answer keeps the folder
  list read-only. To use a different management port append `--port NUMBER`.
- **New Docker release** — install Docker Engine, prepare an image built from
  `deploy/Dockerfile` for the target CPU (Linux amd64 or arm64), and pin its
  registry digest. Create root-owned `/etc/station-agent` with mode 0700.
  Put `ca.pem`, `node.pem` and `node.key` in its `tls` subdirectory, readable
  by container UID 10001. Follow [the transport guide](README.md#distribution-over-public-ips)
  for certificate identity, host firewall and security groups. The new
  device initiates the connection. Allow its address at the gateway on the
  fixed distribution port. Keep EPMD private. Write the following profile
  outside the checkout to `/etc/station-agent/transport.json` with mode 0600.
  Replace the example values, including the image digest, gateway IPv4 address
  and shared cookie. Use short hostnames and a 20–255 character cookie made
  from letters, digits, underscores or dashes.

```json
{
  "node": "studio@studio",
  "role": "hybrid",
  "gateway": "radio@radio",
  "address": "192.0.2.1",
  "port": 24861,
  "image": "registry.example.com/station@sha256:REPLACE_WITH_IMAGE_DIGEST",
  "cookie": "REPLACE_WITH_THE_FLEET_COOKIE",
  "media": ["/srv/music"]
}
```

Docker binds listener port 8000 and the admin port to host loopback.
Arrange an HTTPS listener proxy separately if this node serves the public.
Use an empty media list for listener-only edges. Each local media folder
is mounted read-only as `/media/library-1`, `/media/library-2` and so on.
Grant UID 10001 read and search access. Keep the generated admin password,
container settings and persistent playlists under `/etc/station-agent` private
and backed up. Never rename a running node or reuse its database on a new identity.

1. Enter the exact node name and role. Copy the generated command onto
   the host. It checks the package checksum before running the installer.
   Enter the invitation at the hidden prompt. Keep it out of shell history.
2. Return to **Cluster**, open **Approve**, verify the identity and enter
   the eight digits printed on the host. Both steps share a 15-minute
   window. After five wrong answers or expiry, revoke the request and
   issue a new invitation. Stop the agent before replacing an expired
   credential. Preserve its configuration, move the previous membership
   file aside privately and run the matching agent with `--claim-only`
   as in [manual enrollment](README.md#managed-cluster-nodes). The installer
   refuses to overwrite an installed service.
3. Check `systemctl status station-agent` and the agent report in **Fleet**.
   Verify the gateway sees the peer separately. For a failed fresh boot,
   check `docker logs station-device` and the private `node/run.json` before
   retrying. Keep the volume and credentials. The installer leaves a
   provisioned node isolated until approval.
4. On an active hybrid or origin choose **Library**, mount an approved
   folder, then check the scanned tracks. Use **Playlists** on the same
   device to compose and preview a selection. A new playlist creates a
   mount for everyone. Choose a unique name across the fleet. Confirm the
   owner in **Network** and decode audio through the listener URL. The
   duplicate check covers mounts visible at creation time. Concurrent
   creators and disconnected nodes still require operator coordination.
5. **Programming** assigns one weekly schedule or one standby selection
   per device. The standby follows a distinct existing gateway playlist
   every 30 seconds using genre, artist or album selectors. Supply the
   media on both nodes first. Empty selections leave playback unchanged.
   Configure listener failover separately in **Routing**. Disable automation
   before editing its target. Keep file-based standby assignments separate.

For a manually enrolled agent, use `--manage` and one `--allow-root PATH`
per approved directory in its service command. For installer-managed nodes
see [supervised agent updates](#supervised-agent-updates).
Preserve the existing credentials. Remote programming uses outbound HTTPS
independently of lease renewal. It cannot upload or delete tracks, execute
commands or browse arbitrary paths. A stale report, drain or revoked grant
blocks new operations. A timeout after a change may mean the response was
lost. Reload before retrying. Revision checks protect against stale Console
drafts. Concurrent edits directly through the node API bypass that protection.

## Supervised agent updates

Fleet identifies agent builds by SHA-256. The **Release** value is the
Station server version. Changing agents leaves the server running.
A standalone script can report its build. Switching requires the
unprivileged runner installed with the current package. Deploy Console
first and keep the previous server image during a rolling update.

### Adopt an earlier installer unit

Skip this step for fresh installations. Use an administrator-reviewed
checkout with all three scripts or the verified installer archive.
Save the unit, its overrides, scripts and private credentials before
changing anything. Inspect `systemctl cat station-agent` locally. The
installer requires a matching original command with the same origin,
port, management setting and allowed roots in the same order.

If the only override copied the membership into a private runtime
directory for systemd, archive that drop-in directory outside the unit
search path before adoption. The new unit already performs that copy.
Preserve other customizations and review them separately. Adoption
refuses an existing drop-in directory. For a custom service or a different
credential layout, keep the existing service until you have a compatible
host-specific migration.

Run as root on the enrolled device, substituting its actual options.

```sh
python3 scripts/install-agent.py https://radio.example.com --apply --adopt \
    --port 9101 --manage --allow-root /media/library-1
systemctl is-active station-agent
```

Adoption saves `legacy.service` and `legacy.py` in `/etc/station-agent`
and restarts the agent using its existing membership. It has no previous
supervised build yet. If adoption fails, restore the saved unit, script
and overrides to their original locations with their original permissions,
reload systemd and restart the agent. Check a fresh report before proceeding.

### Stage and switch a build

1. From the trusted target checkout, run the following as root on the device.

   ```sh
   python3 scripts/install-agent.py https://radio.example.com --apply --stage
   ```

   This stages only the agent under `/usr/local/lib/station-agent`.
   The launcher and unit have a separate administrator-controlled lifecycle.
   Keep the initial, selected, previous and staged files. The dynamic user
   records its committed selection in the systemd state directory
   `station-agent-rollout`. Staging alone has no effect on playback.
2. Compare the digest with **Fleet → Agent build**. Choose **Upgrade agent**
   on a connected, active member. Only one agent may be queued or checking
   across the fleet. The request binds the member revision and both digests.
   The next matching heartbeat receives it once. There is no remote shell,
   file upload or arbitrary executable selection.
3. The runner verifies the local digest and starts the trial. Two successful
   renewals with local lease updates must arrive within 12 seconds. A failed
   launch or timeout returns to the last committed build. The 20-second
   isolation deadline still applies during the switch.
4. **Confirmed** requires a subsequent report from the committed build.
   **Restored** requires the prior agent to report its return. A change of
   membership or missing confirmation can leave **Unconfirmed** after
   60 seconds. Check the current build, service logs, live connection and
   playback before issuing another request. Never infer success from a timeout.
5. For a manual rollback, select **Roll back agent** and verify the previous
   digest and playback. If the same build is staged again after rollback,
   **Upgrade agent** switches back to it. Verify the selected build on each
   host before proceeding. Use the [Compose rollout](#controlled-changes)
   for changes to the Station release.

## Request a maintenance task

Use `scripts/fleet-task.py` on a trusted administration host with access to
the live Console SQLite file. Keep the plan outside git with mode 0600.
The member ID is the number in the device link or the authenticated
`/api/fleet` result. For example, publish generated audio to a new
directory on a shared filesystem visible to that device.

```json
{"member_id":7,"node":"studio@studio","label":"Morning rotation","kind":"Publish",
 "source":"/srv/approved/morning","destination":"/srv/shared/morning-v2"}
```

1. Advertise the plan with `python3 scripts/fleet-task.py /path/console.sqlite3 /private/plan.json`.
   Fleet shows the task label and state. Paths, SSH configuration and
   image references remain local.
2. Select the member in **Fleet**, review the task and choose **Request**.
3. Review the private plan independently. Within five minutes, repeat the
   command with `--apply` to run it once. Review the result and verify
   playback. Advertise again for a new request. Investigate interrupted
   tasks marked Running before clearing their state.

For a Compose-managed service use `Upgrade` or `Rollback` and replace
`source` and `destination` with a `deployment` object containing one
[rollout inventory entry](#controlled-changes), including its pinned target
image and explicit maintenance confirmation. Stage the image first. Set
maintenance with at least five minutes left, drain listener nodes, move
hosted sources and verify zero local listeners. Wait for fresh gateway and
agent observations. A healthy container still requires listener verification.
The standalone Docker bootstrap uses a different lifecycle. Its image and
data paths are recorded locally for administrator-managed replacement.

## Enroll and inspect

1. Provision the station host and its [distribution transport](README.md#distribution-over-public-ips).
   Keep the management API on loopback. Set the managed role before boot.
2. In **Fleet → Cluster**, invite the exact Erlang name and role. On
   Linux with systemd, put the local management password in the root-owned
   mode 0600 file `/etc/station-agent/admin`. Copy `install-agent.py`,
   `station-edge.py` and `agent-runner.py` together. Run the following on that node as root.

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
