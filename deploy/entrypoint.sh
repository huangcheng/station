#!/bin/sh
# The container's entry point. The release starts as it always did; the one
# thing added is the distribution cookie, which the release's own script
# reads from $HOME/.erlang.cookie. $HOME is a fresh tmpfs on every boot, so a
# node that joins a cluster takes the shared cookie from the environment and
# writes it here, where the release expects to find it.
#
#   STATION_CLUSTER_COOKIE   the cookie every node of the fleet shares.
#                            Unset on a single node: the release then generates
#                            one, as it always has.
set -eu

# The address epmd listens on, from the runtime environment. Left unset,
# epmd listens on every interface, which is what a node of a fleet needs;
# a host that should keep it on the loopback sets the address. The Dockerfile
# used to freeze a default here: a Dockerfile ENV substitutes its ${...} at
# build time, when the setting is unset. epmd refuses a wildcard address, so
# it is either a real one or nothing.
if [ -n "${ERL_EPMD_ADDRESS:-${STATION_EPMD_ADDRESS:-}}" ]; then
    ERL_EPMD_ADDRESS=${ERL_EPMD_ADDRESS:-$STATION_EPMD_ADDRESS}
    export ERL_EPMD_ADDRESS
else
    unset ERL_EPMD_ADDRESS
fi

if [ -n "${STATION_CLUSTER_COOKIE:-}" ]; then
    # Written to a temp file and renamed into place: a rename over the old
    # cookie is atomic and needs no permission on it, so a read-only cookie
    # from a previous start is replaced, never removed, and the node is never
    # left without one. mktemp gives the temp file a name of its own, so a
    # temp left by an interrupted start, read-only once written, cannot block
    # this one. The umask is scoped to this subshell: it is inherited across
    # exec, and the release's own files (logs the host reads, the cache, the
    # playlists) keep their usual mode.
    cookie=$STATION_CLUSTER_COOKIE
    (
        umask 077
        tmp=$(mktemp "$HOME/.erlang.cookie.XXXXXX")
        trap 'rm -f "$tmp"' EXIT
        printf '%s' "$cookie" > "$tmp"
        chmod 400 "$tmp"
        mv "$tmp" "$HOME/.erlang.cookie"
    )
    # Nothing reads it again, and the Erlang VM and every port program it
    # spawns (ffmpeg among them) would otherwise inherit the secret.
    unset STATION_CLUSTER_COOKIE cookie
fi

. "$(dirname "$0")/distribution.sh"
exec "$@"
