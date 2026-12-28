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
    umask 077
    printf '%s' "$STATION_CLUSTER_COOKIE" > "$HOME/.erlang.cookie"
    chmod 400 "$HOME/.erlang.cookie"
fi

exec "$@"
