# station cluster — design

## Intent

A source connects to one node of an Erlang cluster; listeners on any other
node receive the audio as Erlang messages; a fallback chain may name a mount
that lives on another node; and every node answers `/admin/stats`,
`/status-json.xsl`, `GET /mount` and `.m3u` exactly as a standalone Icecast
would. The cluster is invisible on the wire.

This serves the second governing principle in `AGENTS.md` (leverage OTP:
mounts addressable from any node, location-transparent messages, a
listener's fallback may be another node's mount) without breaking the first
(obey the Icecast spec): the Icecast 2.4.4 source has no cluster concept,
so nothing new may appear in a response, a header or the stats tree.

## Why now

Plans 1 to 3 made `station` a complete single-node Icecast. `docs/design.md`
and `AGENTS.md` both promise the distributed behaviour, and `src/` has no
`{global, ...}`, no `pg`, and no cross-node handling: a mount is found only
through a node-local ETS table, and the stats tree counts only the local
node's sockets. The relay plan deferred its cross-node subscribe to this
work.

## Goals

- A `SOURCE` on node A and a `GET /live` on node B: B's listener receives
  the same bytes, ICY framing and burst a local listener would.
- `/admin/stats`, `/status-json.xsl`, `/status.xsl`, `/admin/listmounts`
  and `/admin/listclients` show the cluster's mounts with the same numbers
  on every node.
- `/admin/killsource`, `moveclients`, `metadata`, `fallbacks` and
  `killclient` issued on any node act on a mount wherever it lives.
- A fallback chain resolves across nodes. When a mount's home node dies,
  its remote listeners follow the fallback chain on their own node, exactly
  as they do when a source disconnects.
- A node with no cluster configuration behaves exactly as before.
- All of it is tested with two nodes in one VM (`peer:start/1`).

## Non-goals

- Replicating a mount's ring buffer or source to survive the home node's
  death. Icecast promises a listener the fallback chain on source loss, not
  continuity; a cluster must not promise more.
- Any new endpoint, header, status or stats tag. The only addition to the
  configuration surface is `<cluster>` (below).
- Synchronising `<mount>` blocks between nodes. Each node reads its own
  `icecast.xml`; a mount block applies on the node the source connects to.
- HTTP relay between cluster peers. HTTP relay stays for peers outside the
  cluster, unchanged.

## Anti-goals

- A client that can tell which node it is talking to, beyond `<hostname>`.
- A leader or a single point of failure in the mount registry.
- `rpc:call` on the audio path. Audio is `{audio, Bytes}` to a pid; where
  the pid lives is not the sender's concern.

## Constraints

- Erlang/OTP 27 or newer, no external deps (`kernel`, `stdlib` only for
  this work: `pg`, `net_kernel`, `erpc`, `peer`).
- `AGENTS.md`: spec on the wire, `Ruling:` lines for every deviation, tests
  at the wire level, two nodes in one VM, no real hostnames.
- The release's `vm.args` already pins distribution to the loopback
  interface; a cluster deployment changes that line, nothing else.

## Approaches considered

1. **`{global, Name}` registration for mounts.** Smallest diff. Rejected:
   `global` elects a leader and resolves a netsplit by keeping one winner,
   so two nodes can each believe they host `/live`, and it does nothing for
   the stats tree, which stays per-node.
2. **`pg` scope as the cluster-wide mount registry; the mount's home node
   owns its stats and publishes absolute values to peers.** Chosen. `pg`
   has no leader, converges without locks, and `get_members/2` is a local
   ETS read. Listeners subscribe to the mount pid directly wherever it
   lives, so the existing message path carries the audio across nodes
   unchanged. The home node owning the counters keeps a single writer per
   mount, which is the invariant the single-node stats already rely on.
3. **Full replication: every node holds a copy of every mount's ring.**
   Rejected: it multiplies cross-node audio traffic by the node count to
   buy continuity the spec does not promise, and it makes "which copy is
   the source" a new problem.

## The design

### Cluster configuration

A station-only element, recorded as a Ruling because Icecast has none:

```xml
<cluster>
  <node>b.radio.example.com</node>
  <node>c.radio.example.com</node>
</cluster>
```

Each node lists the peers it connects to; `<node>` may repeat. The element
is optional. Without it the node never connects to anything and every code
path below reduces to the local one. It is read with the rest of
`icecast.xml` (SIGHUP re-reads it).

### Membership: `ice_cluster`

A supervised `gen_server` started by `ice_sup` after the registry and
before the listeners. On boot and on `nodeup` it calls
`net_kernel:connect_node/1` for each configured peer that is not already
connected; it retries a peer that refuses every 5 s. It joins the `pg`
scope `ice_cluster` under the group `nodes`, so any node finds every
peer's `ice_cluster` pid with a local read, and it logs `nodeup` and
`nodedown` for peers. It implements `code_change/3`.

### Mount registry across nodes

`pg` groups hold pids, not names, so the cluster view is carried by two
messages rather than looked up. On `init` a mount process sends
`{mount_up, Name, Self, Props}` to every `ice_cluster` pid in the `nodes`
group, and `{mount_down, Name}` in `terminate`; each receiving node's
registry applies them to a replicated `{Name, Pid}` map and monitors the
remote pid, so a lost node drops its mounts without a message. `pg` is used
for one thing only, finding the peers' `ice_cluster` pids, and no lookup
ever makes an `rpc`. `ice_mount_registry:whereis/1` reads the local table
first, then the replicated map: both are ETS, so the listener and admin
paths stay lock-free reads. A mount that moves nodes (its home node died
and a source reconnects elsewhere) reaches every node by the same message.

A mount that comes up while a peer is still connecting is announced to
that peer late: on `nodeup`, `ice_cluster` asks the new peer for its mount
list once (`erpc:call` to the peer's `ice_cluster`, off the audio path)
and replays the local list to it.

`ice_mount:attach/4` still fails with `mount_in_use` when a live mount of
the same name exists anywhere in the cluster, so a source cannot start a
second `/live` on another node.

### Audio and listener subscriptions

Nothing on the audio path changes. `ice_listen_conn` subscribes through
`ice_mount:subscribe/2`, which is a `gen_server:call` to the mount pid;
when the pid is remote the call is a distributed one and the reply carries
the burst. `ice_mount` monitors each subscriber; a remote subscriber that
dies or loses its node yields `'DOWN', ..., noconnection`, which the mount
already treats as a dead listener and drops. The listener monitors the
mount pid instead of only recording it, and treats `noproc` and
`noconnection` alike: the mount is gone, follow the fallback chain.

### Source loss across nodes

`ice_mount:terminate/2` runs only on the home node and cannot reach a
remote listener when the node is dying. Listeners therefore do not depend
on the `{mount_fallback, ...}` message alone: `ice_listen_conn` monitors
the mount pid, and on `noproc` (the mount stopped normally; the
`mount_fallback` message may arrive first and be handled first) or
`noconnection` (the home node was lost) it resolves the fallback chain on
its own node and continues, or closes when the chain is empty. The outcome
for the listener is the same in both cases.

### Stats

The home node owns its mount's counters and remains the only writer for
them: `{listeners, M}`, `{listener_peak, M}`, `{slow_listeners, M}`,
`{bytes_read, M}`, `{bytes_sent, M}` and the source's props. A listener on
another node reports its bumps to the owner with a cast
(`ice_stats:remote_bump/3` sends `{stats_bump, M, Key, N}` to the mount
pid, which applies it locally); the owner then publishes the absolute
values of the mount's counters and props to peers as
`{stats_publish, Mount, Counters, Props}`, and every peer applies them to
its own table with plain inserts (no bumps, so order does not matter).
Each node's `icestats()` therefore reads the same mount numbers from local
ETS. Per-node cumulative counters (`connections`, `client_connections`,
`file_connections`, `stats_connections`) and `listener_connections` stay
local: they count that node's sockets.

`/admin/listclients` needs the listener rows (IP, user agent, connected
seconds, id), which live on the listener's node. The mount records each
subscriber's node with its id; `listeners/1` on a remote mount is answered
by the owner from rows the subscribers publish on subscribe and on title
change. `killclient` on any node reaches the owner, which signals the
subscriber's pid wherever it is.

A mount's source props (`ice-name`, `title`, ...) are published on every
`source_set` and on attach, so `status-json.xsl`, the `.xspf` title and YP
touches read them locally on every node.

### YP

Only the mount's home node lists it, exactly as `yp.c` does: one `sid`
per mount per directory, and `do_yp_touch` reports the mount's listener
count, which the home node owns. A second node listing the same mount
give the directory a duplicate entry with a split listener count. The
`listenurl` therefore names the home node, built from its `<hostname>` and
first listen socket, which is where the source is; this is the same model
as Icecast servers behind a load balancer. Non-home nodes do not `add`.
No change is needed: `ice_yp:mount_up/1` is called from `ice_mount:init`,
which runs only on the home node.

### Mount settings travel with the mount

A `<mount>` block applies on the node the source connects to. A fallback
or a limit written there must still hold on a node whose listener is
following the stream — including when that node is lost and its config
with it. So a mount's portable settings (everything in its block except
`password`, `username` and `authentication`, which never leave the node)
are announced with it and kept by peers in a table that outlives the
pid: a listener resolving a fallback after the home node is gone needs
them exactly then. A peer's own block for the same mount still wins.
Listeners read `ice_mount_registry:settings/1`.

### Admin across nodes

`ice_admin` routes every mount command through `ice_mount:*`, which
resolves through the cluster registry; a remote pid makes the same
`gen_server:call` distributed. `/admin/moveclients` to a mount on another
node sends each subscriber `{move, Dest}`; `ice_listen_conn` already
re-subscribes through `ice_mount:subscribe/2`, which resolves remotely.

### Tests

`test/ice_cluster_tests.erl`, with a second station started by
`peer:start/1` in the same VM: the peer is given its own `ICE_CONFIG` (a
second ephemeral port and its own logdir), connects back to the origin
node, and runs the `ice` application. Cases, all at the wire level:

1. Source on the origin, listener on the peer: the peer's listener
   receives the bytes the source sent, and its response carries the
   source's `icy-name`.
2. `/admin/stats` on the peer lists the mount with `listeners` 1 after a
   peer listener connects, and `status-json.xsl` on both nodes agree.
3. `/admin/killsource` on the peer drops the source on the origin.
4. A fallback configured on the peer catches the origin's mount when the
   origin's source disconnects, and when the peer loses the origin node.
5. `/admin/moveclients` from a mount on the origin to one on the peer
   moves a peer listener.
6. A source that tries to attach the same mount name on the peer while it
   is live on the origin gets `403 Mountpoint in use`.
7. A node with no `<cluster>` block never connects: the registry is
   unchanged and the existing suite passes unchanged.

## Left to the builder

- The shape of the replicated map in `ice_mount_registry` and the exact
  peer-list exchange on `nodeup`.
- How `peer:start/1` is given its config and code path in the test
  harness, and how the peer is stopped on cleanup.
- Whether a remote `gen_server:call` timeout needs a value other than the
  default for the subscribe path.
