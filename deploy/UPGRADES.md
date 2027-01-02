# Upgrades

station is released as a self-contained archive and upgraded in place with
OTP's `release_handler`. Two rules keep that safe:

- **Never extract over an installation.** Each version lives in its own
  directory tree under `RELEASE_ROOT`; the release handler switches between
  them.
- **Keep every archive you have installed.** A patch is built against the
  exact preceding archive and refuses to run without it.

## Fresh install

```bash
# From the repo root
./scripts/build-release.sh           # -> _build/releases/station-<vsn>.tar.gz
export RELEASE_ROOT="$HOME/station"  # a new, empty directory outside _build
mkdir -p "$RELEASE_ROOT" && tar -xzf _build/releases/station-<vsn>.tar.gz -C "$RELEASE_ROOT"
export ICE_CONFIG=/absolute/path/to/icecast.xml
"$RELEASE_ROOT/bin/station" foreground
```

`build-release.sh` publishes atomically and **refuses to replace an existing
archive**: a version number is a promise that the bytes behind it never
change. To rebuild a version that was never installed, move its archive out
of `_build/releases` first.

Use the same account and a private, writable `HOME` for every command: the
launcher and the node share `$HOME/.erlang.cookie` for `eval`, `upgrade`
and `versions`.

A fresh install is also how a release with playlists is first deployed:
`<playlists><dir>` does not exist yet, and the node creates the schema
there the first time it starts with the element present. Keep the
directory across restarts and upgrades (a volume, in Docker); it holds
the playlists. Mnesia records the node name in the schema, so `-sname`
must not change while the directory is in use.

### Scanner and agent rollout

The persistent tag cache adds a playout module and changes scanner state.
Use a fresh release or a replacement image for this upgrade. Keep the
playlists volume and node identity. The first scan probes files and writes
`playout-tags.cache` beside the playlist database. This file contains private
metadata and is disposable. A rollback to a release without caching ignores it.

[Supervised agent updates](FLEET.md#supervised-agent-updates) switch the
outbound Python agent separately. They leave the OTP release and its data
directory in place.

### Playlists: the schema

Playlists are kept by Mnesia in `<playlists><dir>`, with a schema version
of its own (`ice_playlists_schema`). A later release that changes the
schema carries a migration; it runs when the node starts, before the
API listens, and applies once: a node restarted on the same directory
runs nothing again. A migration that fails stops the node from starting
with `{error, {migration, Version, Reason}}` in the log, leaving the
directory as it was, so the previous release still starts on it. A
migration is a code change like any other and needs no step at upgrade
time: install the release and start it.

The data directory is not part of the release archive. Back it up as the
operator's data it is; an upgrade never rewrites it beyond what a
migration does.

`upgrade.sh` refuses when the node is not rooted at `RELEASE_ROOT`, when the
permanent release is not the one the patch was built from, when a *different*
release is current (an earlier upgrade that installed but never became
permanent), when the installed files differ from the base archive, or when
another package for that version is already staged. Staging a package is
atomic: an interrupted copy leaves only a `.tmp` behind and never blocks the
retry.

A fresh install is also the answer for a change to `icecast.xml` structure,
a mount's state record, or the Erlang/OTP release. Stop the old node, install
the new version into a **new** `RELEASE_ROOT`, and start it there.

## Compatible patches

A patch is an **adjacent** version (`0.1.0` → `0.1.1`) that changes only
module code. Every `gen_server` implements `code_change/3`, so a module can
be reloaded under a live process; today every one is the identity, meaning
**no process state changes shape** in a patch.

```bash
export RELEASE_ROOT="$HOME/station"  # the running installation
./scripts/prepare-upgrade.sh 0.1.1    # builds the patch against 0.1.0
./scripts/upgrade.sh 0.1.1            # installs it on the running node
"$RELEASE_ROOT/bin/station" versions  # 0.1.1 permanent, 0.1.0 old
```

Patches are **not standalone** and install in order (`0.1.0` → `0.1.1` →
`0.1.2`). `upgrade.sh` checks that the node is rooted at `RELEASE_ROOT`, that
the expected version is permanent, and that the installed files still match
the base archive; relx then unpacks, checks, installs and makes the new
version permanent. Listeners keep their sockets and mounts keep their
sources across the switch: `scripts/test-upgrade.sh` proves it with a real
`SOURCE` and a listener.

### What `prepare-upgrade.sh` refuses

The script stops with "use a fresh install" when the patch would change
something a relup cannot do safely. The comparison is of what was built —
`.rel`, `.app` and BEAM md5 — never of intent:

- `vm.args`, or the OTP version or any OTP app's version in the `.rel`;
- the application layout (an app added or removed);
- the **module set** of any app: a module added or removed cannot be expressed
  as `load_module`, and the old code would keep running under the new name;
- any `*_app` or `*_sup` module — startup and supervision are not reloaded
  into running processes;
- the `.app` metadata other than `vsn` (`env`, `applications`, `mod`,
  `registered`): a `load_module`-only appup never restarts the application,
  so the running node would keep the old values.

A refused patch publishes nothing, so the same version number is still
buildable once the cause is addressed.

The release with playlists is such a patch, from any release before it:
`ice_ext` declares `mnesia` (its `applications` changed) and every app
gained modules. A node running an earlier release moves to it by a fresh
install, not by `upgrade`.

### Downgrade

The same package carries the downgrade instructions. `"$RELEASE_ROOT/bin/station"
downgrade 0.1.0` runs them: verified to restore the previous code and make
the previous version permanent. It reloads code only; it does not undo
anything the newer version wrote to disk or to process state.

## Development

For iteration without a release, `rebar3 shell` and `code:load_file/1` or
`c:c/1` are enough; restart the shell after a state-record change or when
modules are added or removed.

`./scripts/test-upgrade.sh` is the offline proof: it builds 0.1.0, boots it
with a private node name, port and `HOME`, patches to 0.1.1 while a source
and a listener are connected, and checks the listener keeps receiving audio,
the mount survives, and the new version is permanent after a restart. Run it
before publishing a patch.

## In Docker

The production container runs `station foreground` from a single-version
image, so a patch is applied by rebuilding the image (`docker compose build
&& up -d`) and restarting: that is a **restart**, not a relup, and listeners
are reconnected by their clients. A true in-place relup needs a long-lived
`RELEASE_ROOT` on the host, which the container does not have. Use the
procedure above when running the release directly on a host.
