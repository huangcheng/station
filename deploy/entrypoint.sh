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

# The address epmd listens on, from the runtime environment. A Dockerfile ENV
# cannot carry it: its ${...} is substituted at build time, when the setting
# is unset, so the default was frozen into the image and epmd kept listening
# on the loopback whatever compose asked for. Unset, loopback only.
if [ -z "${ERL_EPMD_ADDRESS:-}" ]; then
    ERL_EPMD_ADDRESS=${STATION_EPMD_ADDRESS:-127.0.0.1}
fi
export ERL_EPMD_ADDRESS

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

exec "$@"
