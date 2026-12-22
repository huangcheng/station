# ADR 1: Icecast core and station extensions are separate apps

## Status

Accepted.

## Context

`station` has two governing principles (`AGENTS.md`): obey the Icecast
specification on the wire, and use Erlang/OTP underneath. The cluster work
added the second principle's flagship feature — mounts replicated across
nodes — but wove it through the core modules: `ice_mount` announced itself
to peers and published stats, `ice_stats` knew about remote listeners,
`ice_fallback`, `ice_listen_conn`, `ice_yp` and `ice_stats` read replicated
mount settings instead of config, and `ice_config` parsed the station-only
`<cluster>` element. The wire stayed 100% Icecast, but the code did not:
no core module could any longer be read as "the Icecast mount".

## Decision

Two OTP applications in one repository, one extension point between them.

```
apps/ice/      the core: Icecast 2.4.4, and nothing else
apps/ice_ext/  station-only features; today the cluster
```

- `ice` implements the Icecast 2.4.4 documentation and source. It has no
  knowledge of any extension by name, parses no station-only config
  element, and passes the full wire-level suite with no extension loaded.
- `ice_ext` depends on `ice`. It is loaded by the release; a release that
  omits it is a complete, standalone Icecast server.
- The only coupling is `ice_hooks`, a module in `ice` that names every
  point at which an extension may observe or alter core behaviour. Each
  hook has a core default that is the Icecast behaviour. An extension
  registers a handler for some or all hooks at startup; the handler is a
  plain Erlang module. `ice_hooks` applies the hooks in registration order.

### Hooks

| Hook | Core default | Cluster handler |
|---|---|---|
| `config_elements/0` | `[]` | `[{cluster, fun parse_cluster/1}]` — station-only `<cluster>` |
| `mount_up(Mount, Pid, Props, Settings)` | `ok` | replicate to peers |
| `mount_down(Mount, Pid)` | `ok` | retract from peers |
| `whereis_mount(Mount, LocalPid)` | `LocalPid` | a peer's pid when none is local |
| `mount_settings(Mount, OwnSettings)` | `OwnSettings` | own block, else the settings a mount carried from its home node |
| `listener_bump(Mount, MountPid, Key, N)` | `ice_stats:bump({Key, Mount}, N)` | send to the home node when the mount is remote |
| `mount_lost(Mount, From, Dest, ListenerState)` | follow `Dest`, or finish when `none` | when the home node reports `none`, try the listener's own chain |

Settings that travel with a mount (`mount_up/4`'s `Settings`) are produced
by `ice_mount:portable_settings/1`, which is in the core because it is a
property of the `<mount>` block, not of clustering: the core strips
credentials, the extension decides what to do with the rest.

### What stays in core because it is Icecast

Everything a client can see: the stats tree, the admin API, fallback
chains, YP, authentication, relay, the web pages, and the fixes the
cluster work surfaced in those (killsource closing the source connection,
`listclients` showing each listener's own address, the ICY title seeded
for a late listener). Those were spec bugs, not features.

### What stays in core because it is generic

`ice_mount_registry` keeps the local mount table; the remote table and the
replicated settings table move to `ice_ext`. `ice_stats` keeps its local
counters; `publish_apply`, `source_remote` and `remote_bump` move to the
extension, which applies replicated values through a generic
`ice_stats:apply_source/3` the core exposes for any mirror.

## Consequences

- A core module can be read against the spec again. `grep -r ice_ext
  apps/ice` finds nothing.
- The release stays one artifact (`station`) with both apps; a core-only
  release is `relx` without `ice_ext`.
- One function-call indirection is added on the listener's write path
  (`listener_bump` per chunk). The hook lookup is an ETS read; the cost is
  measured in the ADR's verification.
- `<cluster>` is parsed by the extension, so `ice_config` no longer knows a
  station-only element exists. The extension reads its own element through
  `ice_hooks:config_elements/0` and keeps the result in its own ETS table.
- The wire must not change. `scripts/e2e-cluster.sh` and the full suite
  are the proof.
