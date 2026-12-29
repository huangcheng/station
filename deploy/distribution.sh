# Sourced before launching the release. With no TLS path, the normal local
# distribution settings remain unchanged. Both directions require a peer cert.
if [ -n "${STATION_DIST_TLS_DIR:-}" ]; then
    for station_file in ca.pem node.pem node.key; do
        if [ ! -r "$STATION_DIST_TLS_DIR/$station_file" ]; then
            echo "Missing distribution TLS file: $station_file" >&2
            exit 1
        fi
    done
    ERL_AFLAGS="${ERL_AFLAGS:-} -proto_dist inet_tls -ssl_dist_opt server_fail_if_no_peer_cert true"
    for direction in server client; do
        ERL_AFLAGS="$ERL_AFLAGS ${direction}_verify verify_peer ${direction}_certfile $STATION_DIST_TLS_DIR/node.pem ${direction}_keyfile $STATION_DIST_TLS_DIR/node.key ${direction}_cacertfile $STATION_DIST_TLS_DIR/ca.pem"
    done
    if [ -n "${STATION_MANAGED_ROLE:-}" ] || [ "${STATION_MANAGED_EDGE:-}" = 1 ]; then
        ERL_AFLAGS="$ERL_AFLAGS server_verify_fun {ice_edge,verify_peer,[]}"
    fi
    if [ -n "${STATION_DIST_PORT:-}" ]; then
        ERL_AFLAGS="$ERL_AFLAGS -start_epmd false -erl_epmd_port $STATION_DIST_PORT"
    fi
    export ERL_AFLAGS
fi
