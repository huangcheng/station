#!/usr/bin/env bash
# Apply a prepared patch to an explicitly selected local installation.
set -euo pipefail

die() { echo "$*" >&2; exit 1; }
if [[ $# != 1 || ! $1 =~ ^([0-9]+\.[0-9]+)\.([1-9][0-9]{0,8})$ ]]; then
    die "Usage: RELEASE_ROOT=/path/to/installation $0 <next-patch-version>"
fi
to=$1
from="${BASH_REMATCH[1]}.$((BASH_REMATCH[2] - 1))"
project=$(cd "$(dirname "$0")/.." && pwd -P)
out="$project/_build/releases"
archive="$out/station-$to.tar.gz"
[[ -n ${RELEASE_ROOT:-} ]] || die "Set RELEASE_ROOT to the running installation."
root=$(cd "$RELEASE_ROOT" && pwd -P)
[[ "$root/" != "$project/_build/"* ]] || die "Do not run an installation inside _build."
bin="$root/bin/station"
[[ -x "$bin" ]] || die "No release launcher at $bin"
[[ -f "$archive" ]] || die "Run scripts/prepare-upgrade.sh $to first."
tar -tzf "$archive" "releases/$to/relup" "bin/station-$to" >/dev/null

# A different installation can share the same node name and cookie.
[[ $("$bin" rpc code root_dir) == "\"$root\"" ]] || die "No running node rooted at $root."
permanent() {
    [[ $("$bin" eval "lists:keymember(\"$1\", 2, release_handler:which_releases(permanent)).") == true ]]
}
permanent "$from" || die "Expected running permanent release $from."
# The relup is matched against the release that is running now. A boot reports
# only its permanent release as running; `current` exists solely after an
# upgrade that installed but never became permanent, which must not be
# mistaken for $from.
running="$("$bin" eval 'case release_handler:which_releases(current) of
    [] -> "permanent_only";
    [{_, V, _, _}] -> "current:" ++ V
end.' | tr -d '"')"
[[ $running == permanent_only || $running == "current:$from" ]] \
    || die "The running release is ${running#current:}, not $from; the patch only applies to $from."

# A reused version number is not evidence that the binaries match the base.
stage=$(mktemp -d "${TMPDIR:-/tmp}/station-check.XXXXXXXX")
staged_tmp=
trap 'rm -rf "$stage"; [[ -z "$staged_tmp" ]] || rm -f "$staged_tmp"' EXIT
base="$out/station-$from.tar.gz"
[[ -f "$base" ]] || die "Missing the base archive $base; keep every published archive."
files=("lib/ice-$from" "lib/ice_ext-$from" "lib/playout-$from" "releases/$from/start.boot" "releases/$from/vm.args" "releases/$from/sys.config")
tar -xzf "$base" -C "$stage" "${files[@]}"
for file in "${files[@]}"; do
    diff -qr "$stage/$file" "$root/$file" || die "Installed $from differs from the patch base."
done

dest="$root/releases/station-$to.tar.gz"
if [[ -e "$dest" ]]; then
    cmp "$archive" "$dest" || die "A different package for $to is already staged."
else
    [[ ! -e "$root/releases/$to" ]] || die "Version $to already exists in the installation."
    # Stage under a temp name and rename: an interrupted copy must not leave a
    # truncated package that blocks the next attempt as "a different package".
    staged_tmp="$dest.tmp.$$"
    cp "$archive" "$staged_tmp"
    mv "$staged_tmp" "$dest"
fi

"$bin" upgrade "$to"
cmp "$bin" "$root/bin/station-$to"
permanent "$to" || die "Could not verify permanent release $to."
