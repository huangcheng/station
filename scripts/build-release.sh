#!/usr/bin/env bash
# Publish a clean install archive. Never assemble into a running release.
set -euo pipefail
cd "$(dirname "$0")/.."

out="$PWD/_build/releases"
mkdir -p "$out"
stage=$(mktemp -d "$out/.build.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT

rebar3 as prod tar -o "$stage" >/dev/null
vsn=$(awk '{print $2}' "$stage/station/releases/start_erl.data")
if [[ ! -d "$stage/station/lib/ice-$vsn" || ! -d "$stage/station/lib/ice_ext-$vsn" || ! -d "$stage/station/lib/playout-$vsn" ]]; then
    echo "The three apps and the release version must match ($vsn)." >&2
    exit 1
fi
archive="station-$vsn.tar.gz"
[[ -f "$stage/station/$archive" ]] || { echo "The tar step did not produce $archive." >&2; exit 1; }
[[ ! -e "$out/$archive" ]] || { echo "$out/$archive already exists. Existing versions are never replaced; see deploy/UPGRADES.md." >&2; exit 1; }
# A same-filesystem link publishes atomically and would still fail if two
# builds raced for the same name.
if ! ln "$stage/station/$archive" "$out/"; then
    echo "Cannot publish $archive. Existing versions are never replaced; see deploy/UPGRADES.md." >&2
    exit 1
fi
echo "Fresh install: $out/$archive"
