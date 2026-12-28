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

if [ -n "${STATION_CLUSTER_COOKIE:-}" ]; then
    # Written afresh each start: a cookie file is read-only once written, so an
    # existing one is removed first, or a restart over a persistent $HOME
    # would fail on it and the node would never start. The umask is scoped to
    # this subshell: it is inherited across exec, and the release's own files
    # (logs the host reads, the cache, the playlists) keep their usual mode.
    rm -f "$HOME/.erlang.cookie"
    cookie=$STATION_CLUSTER_COOKIE
    (
        umask 077
        printf '%s' "$cookie" > "$HOME/.erlang.cookie.tmp"
        chmod 400 "$HOME/.erlang.cookie.tmp"
        mv "$HOME/.erlang.cookie.tmp" "$HOME/.erlang.cookie"
    )
    # Nothing reads it again, and the Erlang VM and every port program it
    # spawns (ffmpeg among them) would otherwise inherit the secret.
    unset STATION_CLUSTER_COOKIE cookie
fi

exec "$@"
