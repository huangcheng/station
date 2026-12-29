#!/usr/bin/env bash
# The container entry point, by behaviour: the fleet cookie is written where
# the release reads it, the node's umask is not the cookie's, a start over an
# existing cookie or a stale temp succeeds, and the secret is not inherited.
set -euo pipefail
cd -P "$(dirname "$0")/.."
entry=deploy/entrypoint.sh
tmp=$(mktemp -d "${TMPDIR:-/tmp}/station-entrypoint.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

home="$tmp/home"
mkdir -p "$home"
run() { HOME="$home" "$entry" sh -c "$1"; }

# 1. The cookie: the exact value, no newline, read-only, nothing else written.
out=$(STATION_CLUSTER_COOKIE=abc123 run 'cat "$HOME/.erlang.cookie"; echo; stat -c %a "$HOME/.erlang.cookie" 2>/dev/null || stat -f %Lp "$HOME/.erlang.cookie"')
[[ $out == $'abc123\n400' ]] || fail "cookie written wrong: $(printf %q "$out")"
[[ $(ls -A "$home" | grep -c erlang.cookie) == 1 ]] || fail "more than a cookie file left behind: $(ls -A "$home")"

# 2. The umask of the node is not the cookie's: a file the release creates
#    keeps the usual mode, or logs the host reads would become owner-only.
#    The harness pins the umask it hands to the entry point, around the call,
#    never inside the node's own command: a umask set there would reset a
#    leaked one before the check, and a leak would pass. Under 022 a file is
#    644; a leaked 077 makes it 600.
mode=$(umask 022; STATION_CLUSTER_COOKIE=abc123 run 'touch "$HOME/made-by-node"; stat -c %a "$HOME/made-by-node" 2>/dev/null || stat -f %Lp "$HOME/made-by-node"')
[[ $mode == 644 ]] || fail "the node inherited the cookie's umask: under 022 a file it made is $mode, not 644"

# 3. A restart over an existing read-only cookie succeeds, and replaces it.
out=$(STATION_CLUSTER_COOKIE=new456 run 'cat "$HOME/.erlang.cookie"')
[[ $out == new456 ]] || fail "a restart over an existing cookie did not replace it: $out"

# 4. A temp file left by an interrupted start is read-only, and must not
#    block the next one. It is named as the earlier entry point named its
#    temp, which is what makes this case fail on that one: the temp now has a
#    name of its own, and a start removes only what it created.
stale="$home/.erlang.cookie.tmp"
printf 'stale' > "$stale" && chmod 400 "$stale"
out=$(STATION_CLUSTER_COOKIE=third run 'cat "$HOME/.erlang.cookie"')
[[ $out == third ]] || fail "a stale read-only temp blocked the start: $out"
[[ $(cat "$stale") == stale ]] || fail "a temp this start did not create was altered or removed"
chmod 700 "$home" && rm -f "$stale"

# 5. The secret is not inherited by the VM or by any port program it spawns.
out=$(STATION_CLUSTER_COOKIE=abc123 run 'echo "${STATION_CLUSTER_COOKIE:-unset}"')
[[ $out == unset ]] || fail "the cookie is still in the node's environment"

# 6. Unset: nothing is written, and the release generates a cookie as before.
mkdir -p "$tmp/home-unset"
out=$(env -u STATION_CLUSTER_COOKIE HOME="$tmp/home-unset" "$entry" sh -c 'ls -A "$HOME" | grep -c erlang.cookie || true')
[[ $out == 0 ]] || fail "a cookie was written with none configured"

# 7. The epmd address: from the runtime environment, not baked at build time.
# 7. epmd's listen address: a given one is exported, and unset means unset,
#    which is what makes epmd listen on every interface.
out=$(env -u ERL_EPMD_ADDRESS STATION_EPMD_ADDRESS=172.25.0.3 HOME="$tmp/home-unset" "$entry" sh -c 'echo "$ERL_EPMD_ADDRESS"')
[[ $out == 172.25.0.3 ]] || fail "epmd address is not the runtime one: $out"
out=$(env ERL_EPMD_ADDRESS= STATION_EPMD_ADDRESS= HOME="$tmp/home-unset" "$entry" sh -c 'echo "${ERL_EPMD_ADDRESS-unset-marker}"')
[[ $out == unset-marker ]] || fail "an unset epmd address was defaulted: $out"
out=$(env ERL_EPMD_ADDRESS= STATION_EPMD_ADDRESS= HOME="$tmp/home-unset" "$entry" sh -c 'echo "${ERL_EPMD_ADDRESS-unset-marker}"')
[[ $out == unset-marker ]] || fail "an empty epmd address was kept: $out"

echo "entrypoint: all green"
