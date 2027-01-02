# Station roadmap

Station should be easy to run on one machine and easy to extend to several
nodes without changing how sources connect or listeners tune in.

These milestones describe release goals. The version numbers are planning
labels, with no promised dates. Work can span milestones. For example, the
server already supports cross-node listening, while v0.4 focuses on what
happens when that connection breaks.

The [fleet implementation record](docs/superpowers/plans/2026-12-30-fleet.md)
tracks the six work areas across these milestones. It separates reproducible
local tests from production verification.

The [v0.4–v1.0 verification report](docs/superpowers/plans/2027-01-02-release-evidence.md)
covers the current development tree. Both releases carried 64 loopback
listeners for five minutes each. The managed test compares the Console
with real sockets through fallback and reapproval. Physical device power
and background playback, sustained network partitions, longer endurance
tests and a staged restore of hosted artifacts remain open.

## v0.1 — Reliable single-node broadcasting

**Goal:** A first-time operator can get from a clean checkout to audible
test audio in five minutes once the prerequisites are installed.

- Walk through the [quick start](README.md#run) on a clean machine. Record
  the prerequisites, time to first audio and any manual fixes.
- Verify source connections, listener audio, ICY metadata, authentication
  and fallback against Icecast 2.4.4. Document known compatibility gaps.
- Disconnect a source and restart a mount process. Check the bytes the
  listener receives on fallback and clean closure when no fallback exists.
- Build and exercise both the standalone core and the full release.

## v0.2 — Operator console

**Goal:** An operator can manage a station from the authenticated
[Station Console](console/README.md).

- Exercise library scanning, playlist creation, playback status, listener
  counts, skip, logs and file recovery against a running station.
- Verify that local monitoring affects only the operator's player. Confirm
  that skipping advances the selected broadcast for every listener on it.
- Test session expiry, unavailable stations and stale data. Keep routine
  operations usable without WebGL.

## v0.3 — Public listening experience

**Goal:** A visitor can open Station Radio, choose a public stream and
listen without an operator account.

- Provide a lightweight player with now-playing information, explicit
  playback controls and clear offline and reconnecting states.
- Offer the cinematic studio as an optional view with local day and night
  lighting. Keep location access opt-in and respect reduced motion.
- Check desktop and mobile playback with WebGL disabled and on a slow
  connection. Verify that a listener can start audio before 3D assets load.
- Confirm that the public experience exposes no operator actions,
  credentials, private library paths or internal node addresses.

## v0.4 — Distributed broadcasting and recovery

**Goal:** An operator can add a second node and predict what listeners
will hear if a source, process or node disappears.

- Follow the [second-node guide](deploy/README.md#a-second-node). Connect
  a source to one node and verify audio, metadata and statistics on another.
- Exercise node loss, network partitions and rejoining. Check mount
  ownership, listener counts and stale registrations after recovery.
- Publish a failure matrix covering configured fallback and clean
  disconnects. Today the cluster shares mount information and forwards
  audio. It does not retain a replica of a lost source's audio.

## v0.5 — Cluster visibility

**Goal:** An operator can identify which node owns a mount, which nodes
serve its listeners and where delivery stopped.

- Expose node health, mount ownership, listener counts and fallback
  events through the operator interface. Keep the Icecast wire format stable.
- Back topology views with observed connections. Distinguish an unreachable
  node or a stale sample from a healthy node with zero listeners.
- Compare the console with real two-node traffic before, during and after
  a failure. Verify that the display converges after the nodes reconnect.

## v0.6 — Programming and library

Verify daily selections across midnight and restarts using generated tracks.
Check the audio at transitions, failed scans, duplicate review and recovery
from invalid imports. Preserve the current broadcast on empty selections.

## v0.7 — Operator access

Verify each permission at the backend. Exercise account changes, session
revocation and audit history across service restarts.

## v0.8 — Studio accessibility and performance

Measure frame time and power use on desktop and mobile. Verify keyboard
controls, reduced motion, WebGL failure and uninterrupted background audio.

## v0.9 — Compatibility and capacity

Run the client matrix and endurance workloads below on both release variants.
Publish repeatable commands, environment details and failure thresholds.

## v1.0 — Production readiness

**Goal:** An operator can evaluate capacity, deploy, upgrade and recover
using published evidence.

- Publish a compatibility matrix covering tested clients, formats,
  authentication methods and known differences from Icecast 2.4.4.
- Run repeatable load and endurance tests with generated audio. Report
  hardware, topology, bitrate, concurrency, test duration, CPU, memory,
  time to first audio and disconnects.
- Rehearse installation, backup, restore, [upgrades](deploy/UPGRADES.md)
  and rollback. Record listener impact and which changes require a restart.
- Link the results and any unresolved limitations from the release notes.

## v1.1 — Device management

Pair a Linux device from Fleet and manage its media and broadcasts from
the existing Console pages. Keep management outbound and preserve playback
on standalone stations. Require explicit local consent for media access
and host changes.

[Device verification](docs/superpowers/plans/2027-01-02-device-control.md)
covers the local workflow. The [reliability rehearsal](docs/superpowers/plans/2027-01-03-device-reliability.md)
checks a warm library restart, a supervised agent switch and rollback with
a live listener, and recovery from Console and gateway outages. Release still
requires clean Linux installations on both target architectures and a staged
host rollout with playback verification.

## Tracking progress

Keep release goals here and implementation steps in
[the platform checklist](docs/superpowers/plans/2026-12-29-station-platform.md). When a goal is met, link the
test, report or release that demonstrates it. A prototype can demonstrate
the interface. Claims about live behavior need a running station.
