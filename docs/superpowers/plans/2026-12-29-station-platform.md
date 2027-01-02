# Station platform implementation checklist

Checked items describe code in this branch. Open items require implementation
or release evidence. Keep the [release goals](../../../ROADMAP.md) and their
existing numbers stable. Preserve the standalone Icecast core throughout.
See the [fleet verification record](2026-12-30-fleet.md) for fleet
scenarios and the [2027-01-02 verification report](2027-01-02-release-evidence.md)
for the OTP 27 results, failure matrix and remaining release checks.

## 1. Public radio · v0.3

- [x] Serve a signed-out player at `/` and direct links at `/listen/<channel>`.
  Poll public metadata, persist favorites and volume locally, show recent
  titles from browser storage and retry audio errors with a bounded delay.
- [x] Add a sleep timer, channel art, selectable studio finishes, an
  installable player and optional region comparison.
- [x] Add media session actions and an opt-in guide with sampled recent titles.
  Exercise Chromium retry, view switching, guide, playback and disconnect.
- [ ] Exercise physical mobile devices, background audio, slow connections,
  disappearing mounts and OS media controls. Replace sampled titles with
  broadcast events and review published metadata for private information.

## 2. Broadcast automation · v0.6

- [x] Add timezone-aware daily playlist selection, preview and explicit apply.
  Replace pending selections at a track boundary. Avoid adjacent identical
  albums across shuffle passes when alternatives exist.
- [x] Add weekday replacements, JSON editing, preview before automatic writes
  and restart reconciliation. Verify clock rollover and repeated hours in tests.
- [x] Exercise the management API with generated audio and decode the changed
  selection on the original connection. Render offline programs with
  loudness normalization, station ID segments and crossfades.
- [x] Edit the week visually, avoid adjacent artists when possible at
  shuffled album boundaries and enable opt-in live normalization and
  crossfading. Give a connected DJ priority during a scheduled window.
- [x] Preview 24 hours, select playback order by slot and decode changed
  audio across an injected midnight with fresh timer processes.
- [x] Decode the healthy playlist during a missing-root scan and a fresh
  listener after release restart.
- [ ] Measure the gap when a DJ window opens or closes.

## 3. Distributed broadcasting · v0.4

- [x] Report configured and connected peers plus observed mount owners.
- [x] Decode the fallback tone after mount loss. Stop and restart a source node,
  check stale mount cleanup and decode fresh audio after rejoin.
- [x] Verify cross-host delivery, listener counts, fallback and rejoin using
  [two isolated hosts](../../../deploy/README.md#test-across-two-hosts).
- [x] Exercise mount loss, distribution link drop, abrupt VM exit and
  rejoin on loopback. Decode fallback on the original socket.
- [ ] Exercise a sustained partition and abrupt loss on separate hosts.
  Record audio gaps, metadata, listener counts and stale owners on each node.
- [x] Route new connections between distinct primary and standby mounts
  at a single gateway. Verify fallback and failback after reapproval.
- [ ] Demonstrate that only one source wins after a split. Evaluate
  regional routing with measured latency and an unavailable region.
  Forwarding audio currently provides no durable replica of a lost source.

## 4. Observability · v0.5

- [x] Show local Erlang memory, listener totals, mount peaks and up to 60
  in-tab observations on Network. Keep missing counts distinct from zero.
- [x] Persist up to 24 hours of network observations and summarize known counts.
  Detect silence and stalled playback separately on an active local monitor.
- [x] Show host traffic, heartbeat history, maintenance and route changes.
- [x] Compare Console mount ownership, listener counts and route changes
  with real sockets through hybrid removal and reapproval on loopback.
- [x] Run recurring audio checks without an open browser. Trigger and clear
  a notification once per simulated incident and verify retention limits.
- [ ] Confirm delivery through real notification providers.

## 5. Media library · v0.6

- [x] Flag matching artist and title pairs for manual review in the library.
- [x] Stage and validate PCM WAV uploads, fingerprint imported samples,
  report free space and reject truncated and duplicate files.
- [x] Stage a verified library on a shared volume and mirror portable
  playlist selectors after local preview on an authorized standby.
- [ ] Compare existing files across formats. Exercise metadata edits, artwork,
  bulk removal, crash cleanup and restoration with generated media.
- [ ] Validate storage capacity reporting and remote storage outages without
  dropping an active stream or losing local catalog entries.

## 6. Operator access · v0.2 and v0.7

- [x] Add an optional Network-only observer and enforce access in FastAPI.
- [x] Add named operator and DJ accounts, assigned-mount skip controls,
  optional TOTP, persistent revocation and bounded mutation records.
  Test DJ and observer denials, restart, account removal and audit contents.
- [x] Check denials across operator routes, account-bound sessions and
  the audit retention limit across restart.
- [x] Document administrator-assisted enrollment and recovery. Confirm that
  previous sessions stay invalid after removing and re-adding an account.
- [ ] Verify direct station audit coverage beyond the tested media mutations.

## 7. Delivery · v0.1, v0.9 and v1.0

- [x] Define CI checks and separate station and console artifacts per revision.
- [x] Generate and check CI manifests. Rehearse SQLite backup and restore in
  tests. Exercise live upgrade, downgrade and reinstall on disposable releases.
- [x] Generate a systemd agent unit, rehearse certificate replacement with
  temporary files and test sequential rollout with simulated rollback.
- [ ] Run hosted CI from a clean checkout and verify downloaded checksums. Install the
  same artifacts in staging, check the shared-host routes and restore a backup.
  Rehearse upgrade and rollback while measuring listener interruption.
- [x] Publish the initial compatibility matrix and five-minute workload
  for both release variants with measured listener and resource data.
- [ ] Run longer endurance and reference interoperability tests on target
  hardware. Keep release promotion manual until verified.

## 8. Studio · v0.3 and v0.8

- [x] Load the optional studio on demand with local lighting and audio meters.
  Share playback with the simple player and preserve reduced-motion controls.
- [x] Adapt hardware rendering scale using 90-frame timing windows. Exercise
  reduced motion and WebGL fallback with generated audio in Chromium.
- [x] Measure headless frame intervals and JavaScript heap at two widths.
  Exercise denied geolocation and camera key handling.
- [ ] Measure frame time, memory and power use on physical devices.

## Local verification · 2026-12-29

These observations used local OTP 29 and generated audio. The OTP 27 CI job
still needs a hosted run. No production station or real library was involved.

| Reproduction | Observation |
| --- | --- |
| `scripts/e2e-cluster.sh` | One connection changed from 440 to 880 Hz. Twelve simultaneous listeners ran for four seconds. The slowest first KiB took 4 ms. After restart one remote mount returned with 440 Hz audio. |
| `scripts/e2e-playlists.sh` | Scheduled a different genre and decoded 880 Hz on the existing connection. Trash and restore passed. |
| `scripts/e2e-console.sh` | Sign-in, playlist creation, skip, outage response and logout passed against a local release. |
| `scripts/test-upgrade.sh` | The test probe reverted to baseline. Received bytes increased from 5,891,072 to 6,710,272 in the second after rollback. Reinstall, the next patch and restart succeeded. |
| `python3 scripts/test-render-program.py` | Three six-second generated tones produced 16 seconds after two overlaps. Measured segment levels differed by less than 2 dB. |
| `node scripts/check-radio.cjs` | Requires a frontend build and local Playwright Chromium. Supply the module path as an argument if installed separately. Uses a simulated directory and generated MP3. |

## Two-host verification · 2026-12-29

Ran `scripts/e2e-two-hosts.py` with image revision `b4f9b0ca77a4` on two
separate Docker hosts connected through Tailscale. Both nodes reported the
same source metadata and one listener on `/live`. After stopping the origin
container, the edge removed `/live` and reported one listener on `/standby`.
The original capture decoded to 440 Hz followed by 880 Hz. On rejoin the
existing listener stayed on standby and a fresh edge connection decoded
440 Hz from the restarted origin. Both test containers were removed.
This used an independent standby source and a controlled stop. Automatic
failback, crash recovery and partitions remain separate tests.

The short concurrency run tests basic delivery only. The byte counts establish
continued reception, without measuring a maximum interruption interval.

## Cluster management

1. Keep transport provisioning separate from enrollment. Store one-use
   invitation digests, per-edge credential digests and membership history
   in Console. Check the operator role and membership revision on writes.
2. Start managed origins, edges and hybrid nodes isolated. Bind the role to both the claim and renewals. Keep grants short, reject new
   listeners while draining and close streams if the grant expires.
3. Display peer connectivity, requested state, agent report and listener
   count separately. Distinguish unknown counts from measured zero.
4. Exercise the operator and agent paths with `scripts/test-console.sh`
   and `STATION_TEST_AGENT=1 scripts/e2e-cluster.sh`. The latter uses
   local HTTPS and two release processes. Check continued audio on the
   draining socket, HTTP 503 on a new socket, resumed audio, isolation on
   expiry and a revoked credential. This covers cooperative agent behavior.
   Public firewall rules and distribution trust are provisioned separately.

The local TLS test decoded 880 Hz followed by 440 Hz on the original
gateway connection after revoking the hybrid. A local listener attached
directly to the hybrid disconnected. This verifies fallback to a separate
source. It does not measure the interruption or demonstrate automatic failback.

The public-IP rollout used a three-node fleet over mutual TLS. Two gateways
initiated connections to one hybrid through a peer-only firewall rule. The
gateway reported four mounts with the album owned by the hybrid. A public
HTTPS listener decoded eight seconds of the album and a local listener on
the hybrid decoded five seconds from a gateway source. The production
rollout did not deliberately disconnect a node. Reproduce the configuration
with the [deployment guide](../../../deploy/README.md#distribution-over-public-ips).

## Verification

Run `rebar3 eunit`, `rebar3 xref`, `rebar3 as core release`,
`rebar3 as prod release`, `python3 scripts/test-schedule.py`,
`scripts/test-console.sh` and `scripts/e2e-cluster.sh`.
See [deployment instructions](../../../deploy/README.md#public-listening-and-observer-access)
before changing routes or enabling a schedule. A successful mount fallback
test covers only that failure mode.
