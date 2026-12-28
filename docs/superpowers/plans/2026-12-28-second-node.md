# A second station node: cross-node audio with live traffic

**Date:** 2026-12-28 · **Ruling:** the cluster is invisible on the wire. No new
endpoint, header, status or stats tag. A listener on node B hears exactly what
a standalone Icecast would send.

## Why

Every cluster test runs two nodes in one VM. No production node B exists, so
replication, cross-node listeners and the fallback chain have never carried
live traffic. Standing up a second node is the step that proves the design.

## Constraints (the spec rules)

- A client cannot tell which node it is talking to, beyond `<hostname>`.
- A node with no `<cluster>` behaves exactly as a standalone server.
- Each node reads its own `icecast.xml`; a mount block applies on the node the
  source connects to. No synchronising `<mount>` blocks.
- Audio is `{audio, Bytes}` to a pid. No `rpc:call` on the audio path.
- Distribution tests stay two nodes in one VM. This plan is a deployment, not a
  change to the core's behaviour, so no new feature in the core.

## Plan

### 1. Node naming, without changing the single-node default

The release pins `-sname station@localhost` and `inet_dist_use_interface
{127,0,0,1}`. That is right for one node and wrong for a fleet. Make the name
and the interface **environment-driven**, keeping the current values as the
default so an unset deployment is unchanged:

- `STATION_NODE_NAME` (default `station@localhost`)
- `STATION_DIST_INTERFACE` (default `127.0.0.1`; node B uses `0.0.0.0`)

`vm.args` is a template; the release's start script substitutes these at boot.
No change to the release's behaviour when they are unset.

### 2. Node B in the same compose project

A second service, `station-b`, on the same Docker network, with:
- `STATION_NODE_NAME=station-b@station-b`, `STATION_DIST_INTERFACE=0.0.0.0`
- its own `icecast-b.xml` whose `<cluster>` names `station@station`
- the shared music volume (read-only) and the same cookie
- its own playlists volume and API port (9101, loopback)

Node A's config gains `<cluster><node>station-b@station-b</node></cluster>`.
A one-peer bootstrap: `pg` discovers the rest transitively.

### 3. Prove it with live traffic

- Both nodes healthy, `net_kernel:nodes()` non-empty on each.
- Create a playlist on **node B** (`/from-b`), source on B.
- A listener on **node A** at `/from-b` receives audio and ICY framing.
- `/admin/stats` on A and B show the same mounts with the same numbers.
- Kill B; A's listener follows the fallback chain or closes cleanly, per spec.
- Bring B back; the mount is heard on A again.

### 4. Unified entry in Caddy

Route by mount name so `radio.example.com/from-b` reaches node B (or either,
since every node answers identically). Keep the existing mounts unchanged.

## Out of scope for this step

- Replicating the playlist store (Mnesia) across nodes. Playlists stay
  per-node, created on the node that owns the mount, per the design's non-goal.
- Zero-config discovery. One bootstrap peer per new node is enough for now.
