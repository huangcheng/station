---
description: Project conventions for station — an Icecast 2 server in Erlang/OTP. Two governing principles: obey the Icecast spec on the wire, and use OTP's distribution and fault-tolerance underneath.
alwaysApply: true
---

# station — project instructions

An Icecast 2 streaming server written in Erlang/OTP. This file overrides the
global `AGENTS.md` only where it says so; everything there (language,
communication, git, protecting existing work) still applies.

## Two governing principles

Every design and code decision serves both. When they conflict, the first
wins on the wire and the second wins underneath it.

### 1. Obey the spec

- The reference is the **Icecast 2.4.x documentation**
  (<https://www.icecast.org/docs/icecast-trunk/>) and, where the docs are
  silent, the **Icecast 2.4.4 source** (`/tmp/icecast-src` when present;
  re-fetch with the tarball URL in `docs/design.md`). The source wins over
  any plan or sketch in this repo.
- A client that works against real Icecast must work here unchanged: the
  same request methods, the same status codes and bodies (`<iceresponse>`,
  `<icestats>`), the same `icecast.xml` elements and defaults, the same
  Shoutcast v1 handshake, the same URL-auth POST fields.
- Never invent an endpoint, header, or config element that Icecast does not
  have. Where behaviour is underspecified, match the source, not convenience.
- When a task brief disagrees with the source, the source wins and the
  deviation is recorded as a `Ruling:` line in the plan ledger.

### 2. Leverage Erlang/OTP

The wire protocol is what clients see; the implementation underneath should
use what OTP is good at, not simulate a single-threaded C server.

- **Distribution.** Mounts are addressable from any node in the cluster
  (`{global, Name}`), so a source can connect to one node and listeners on
  another receive audio as Erlang messages. A listener's fallback chain may
  name a mount on another node. HTTP relay remains for non-cluster peers.
- **Fault tolerance.** Every long-lived process sits under a supervisor with
  a deliberate restart policy. State that matters (stats, config, mount
  registry, htpasswd logins) survives the crash of the process that wrote it
  (ETS heir hand-off or reconstruction from a persistent record). A mount's
  death must never orphan its listeners: they are handed to the fallback
  chain or closed cleanly.
- **Hot code upgrade.** Every `gen_server` implements `code_change/3` and the
  release ships an `appup`. See `station/deploy/UPGRADES.md` lineage in the
  radio repo before touching `*.appup.src`.
- **Let it crash, deliberately.** Handle errors where a decision can be made
  (a source's bad credentials, a listener's eviction); let a supervisor
  restart what cannot be decided. No defensive catch-alls that hide a fault.
- **Location-transparent messages over RPC.** Components talk with plain
  Erlang messages (`{audio, Bytes}`, `{mount_down, M}`); nothing assumes a
  local pid.

## Toolchain

- Erlang/OTP **27 or newer**. Nothing newer than 27 may be used.
- `rebar3`. **No external deps**: `{deps, []}`. `xmerl`, `inets`, `ssl`,
  `crypto`, `kernel`, `stdlib` only.
- `openssl` is needed only for the TLS test's self-signed certificate.

## Commands

| Command | What it proves |
|---------|----------------|
| `rebar3 eunit` | Wire-level suite: real sockets, test-owned sources |
| `rebar3 xref` | No undefined or deprecated calls |
| `rebar3 as prod release` | Release builds: the core and the extensions |
| `rebar3 as core release` | The core alone builds and is a complete Icecast server |

## Layout

```
apps/ice/                the core: Icecast 2.4.4, and nothing else
  src/ice_*.erl          one module per responsibility; module prefix ice_
  src/ice_hooks.erl      the only extension point; every hook has an Icecast default
  test/ice_*_tests.erl   eunit; drive the real wire protocol
  test/ice_test_helpers.erl boots a station on an ephemeral port; not a test module
  config/icecast.xml     the sample config, Icecast-shaped
apps/ice_ext/            station-only features; depends on ice, never the reverse
  src/ice_cluster*.erl   the cluster (see docs/adr/0001-...)
docs/design.md           the design
docs/superpowers/plans/  implementation plans, one file per plan
```

## Conventions

- Four-space indent. `-spec` on every export. English user-visible strings.
- Module prefix `ice_`; application `ice`; release `station`.
- The core obeys the spec and nothing else: no module in `apps/ice` names an
  extension, and `apps/ice` must pass the full suite with no extension loaded.
  A station-only feature goes in `apps/ice_ext` and reaches the core only
  through `ice_hooks`.
- Config keys: hyphenated XML tags become underscore atoms (`queue_size`,
  `mp3_metadata_interval`). Attributes (`type`, `name`, `value`) are read
  from attributes; child elements of the same name are tolerated.
- Every task ends with `rebar3 eunit` and `rebar3 xref` green. Run the suite
  at least three times before committing; a flaky test is a real race until
  proven otherwise.
- Never a real music library; test audio is generated in-process.
- No operator/production hostnames in git. Examples use `radio.example.com`.
- Plans run under superpowers: the ledger at
  `.superpowers/sdd/<plan>/progress.md` holds every `Ruling:`.

## Testing policy — overrides global §7

- Extend `test/ice_*_tests.erl`; keep tests at the wire level (open a socket,
  speak the protocol, assert on bytes). Unit tests of pure helpers are fine
  but never a substitute.
- Tests own their sockets and temp dirs; `with_station/2` cleans up.
- Distribution tests boot **two nodes** in one VM via `peer:start/1` or
  named-process registries; never a real remote host.
