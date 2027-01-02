#!/usr/bin/env bash
# End-to-end check of the cluster in two real OS processes.
#
# Boots two copies of the release (node a, node b) on loopback, with two
# real ffmpeg sources, and verifies what the unit tests cannot:
#
#   1. a source on a is heard by a listener on b (real MP3 bytes, ICY head)
#   2. /admin/stats agrees on both nodes
#   3. listclients on b shows the listener's own user agent
#   4. killing a's mount makes b's listener follow the fallback that is
#      configured ONLY on a (the mount's settings travel with it)
#   5. playout (the release's own source client) streams a music
#      directory into a, and a listener on b hears it
#
# Usage: scripts/e2e-cluster.sh
# Requires: ffmpeg, curl. Leaves logs in a temp dir printed at the end.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/station-e2e.XXXXXX")
WORK=$(cd "$WORK" && pwd -P)
PORT_A=18001
PORT_B=18002
PASS=hackme
FFMPEG_PIDS=""

cleanup() {
    set +e
    [[ -n "$FFMPEG_PIDS" ]] && kill -9 $FFMPEG_PIDS 2>/dev/null
    if [[ -n "${TLS_PIDS:-}" ]]; then
        kill $TLS_PIDS 2>/dev/null
        wait $TLS_PIDS 2>/dev/null
    else
        (cd "$WORK/rel-a" 2>/dev/null && ./bin/station stop >/dev/null 2>&1)
        (cd "$WORK/rel-b" 2>/dev/null && ./bin/station stop >/dev/null 2>&1)
    fi
    sleep 1
    pkill -9 -f "$WORK/rel-" 2>/dev/null
    echo "logs kept in $WORK"
}
trap cleanup EXIT

say() { printf '\n== %s\n' "$*"; }
ok()  { printf '   ok: %s\n' "$*"; }
die() { printf '   FAIL: %s\n' "$*" >&2; exit 1; }

for tool in ffmpeg curl; do
    command -v "$tool" >/dev/null || die "$tool is required"
done

say "build the release"
(cd "$ROOT" && rebar3 as prod release >/dev/null)
REL="$ROOT/_build/prod/rel/station"

# relx reads the cookie before starting a daemon on a clean test host.
if [[ "${STATION_TEST_AGENT:-}" != 1 ]]; then
    export HOME="$WORK/home"
    mkdir -m 700 "$HOME"
    (umask 077; python3 -c 'import secrets; print(secrets.token_hex(24))' > "$HOME/.erlang.cookie")
fi

say "two release copies, each with its own node name"
cp -r "$REL" "$WORK/rel-a"
cp -r "$REL" "$WORK/rel-b"
for n in a b; do
    sed -i.bak "s/^-sname .*/-sname $n@localhost/" "$WORK/rel-$n"/releases/*/vm.args
done

say "configs: /live's fallback is written ONLY on a (the source's node)"
mkdir -p "$WORK/webroot" "$WORK/admin" "$WORK/log-a" "$WORK/log-b"
write_cfg() {  # name, port, peer, extra-mount-block
    cat > "$WORK/node-$1.xml" <<XML
<icecast>
    <hostname>$1.radio.example.com</hostname>
    <location>Earth</location>
    <admin>icemaster@radio.example.com</admin>
    <limits><clients>100</clients><sources>10</sources></limits>
    <authentication>
        <source-password>$PASS</source-password>
        <relay-password>$PASS</relay-password>
        <admin-user>admin</admin-user>
        <admin-password>$PASS</admin-password>
    </authentication>
    <listen-socket><port>$2</port><bind-address>127.0.0.1</bind-address></listen-socket>
    <paths><logdir>$WORK/log-$1</logdir><webroot>$WORK/webroot</webroot>
        <adminroot>$WORK/admin</adminroot></paths>
    <logging><accesslog>access.log</accesslog><errorlog>error.log</errorlog>
        <loglevel>4</loglevel></logging>
    <cluster><node>$3@localhost</node></cluster>
$4
</icecast>
XML
}
origin_extra='<mount><mount-name>/live</mount-name><fallback-mount>/fb</fallback-mount></mount>'
if [[ "${STATION_TEST_AGENT:-}" == 1 ]]; then
    export STATION_TEST_MANAGED=1
    origin_extra+="<playlists><bind>127.0.0.1</bind><port>18021</port><dir>$WORK/origin-db</dir></playlists>"
fi
write_cfg a "$PORT_A" b "$origin_extra"
if [[ "${STATION_TEST_MANAGED:-}" == 1 ]]; then
    peer_extra=""
    if [[ "${STATION_TEST_AGENT:-}" == 1 ]]; then
        peer_extra='<mount><mount-name>/album</mount-name><fallback-mount>/playout</fallback-mount></mount>'
    fi
    write_cfg b "$PORT_B" a "$peer_extra<playlists><bind>127.0.0.1</bind><port>18022</port><dir>$WORK/edge-db</dir></playlists>"
else
    write_cfg b "$PORT_B" a '<mount><mount-name>/playout</mount-name><fallback-mount>/fb</fallback-mount></mount>'
fi

say "a music directory for playout (generated, under the temp dir)"
mkdir -p "$WORK/music"
ffmpeg -hide_banner -loglevel error -f lavfi -i "sine=frequency=440:duration=20" \
    -metadata title="Playout One" -c:a flac "$WORK/music/one.flac"
ffmpeg -hide_banner -loglevel error -f lavfi -i "sine=frequency=550:duration=20" \
    -metadata title="Playout Two" -c:a flac "$WORK/music/two.flac"

if [[ "${STATION_TEST_AGENT:-}" == 1 ]]; then
    # Keep each side on a distinct tone across track changes.
    mkdir "$WORK/album"
    ffmpeg -hide_banner -loglevel error -f lavfi -i "sine=frequency=880:duration=90" -c:a flac "$WORK/album/album.flac"
    cp "$WORK/music/one.flac" "$WORK/music/two.flac"
    export STATION_DIST_TLS_DIR="$WORK/tls"
    mkdir "$WORK/tls"
    (
        cd "$WORK/tls"
        openssl req -x509 -nodes -newkey rsa:2048 -days 1 -subj /CN=TestCA -keyout ca.key -out ca.pem 2>/dev/null
        openssl req -nodes -newkey rsa:2048 -subj /CN=localhost -keyout node.key -out node.csr 2>/dev/null
        printf 'subjectAltName=DNS:localhost,IP:127.0.0.1\nextendedKeyUsage=serverAuth,clientAuth\n' > ext
        openssl x509 -req -in node.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 1 -out node.pem -extfile ext
    )
fi
say "boot both nodes"
# node a also runs playout: the release's own source client, reading the
# music directory and pushing a SOURCE into a's own server.
# relx daemon waits on an unencrypted control RPC. Use the same foreground
# process as Docker for TLS, and own the child PIDs for cleanup.
launch() {
    if [[ "${STATION_TEST_AGENT:-}" == 1 ]]; then
        exec ./bin/station foreground
    else
        ./bin/station daemon
    fi
}
start_source_node() {
(cd "$WORK/rel-a" && . "$ROOT/deploy/distribution.sh" && ICE_CONFIG="$WORK/node-a.xml" \
    PLAYOUT_DIR="$WORK/music" PLAYOUT_URL="http://127.0.0.1:$PORT_A" \
    PLAYOUT_MOUNT="/playout" PLAYOUT_PASSWORD="$PASS" PLAYOUT_ADMIN_PASSWORD="$PASS" \
    PLAYOUT_NAME="playout e2e" PLAYOUT_ORDER="sorted" PLAYOUT_SCAN_MS=1000 \
    launch)
}
start_peer_node() {
(
    cd "$WORK/rel-b"
    export STATION_MANAGED_EDGE="${STATION_TEST_MANAGED:-0}" ICE_CONFIG="$WORK/node-b.xml"
    if [[ "${STATION_TEST_AGENT:-}" == 1 ]]; then
        export STATION_MANAGED_ROLE=hybrid PLAYOUT_DIR="$WORK/album" PLAYOUT_MOUNT=/album
        export PLAYOUT_URL="http://127.0.0.1:$PORT_B" PLAYOUT_PASSWORD="$PASS" PLAYOUT_ADMIN_PASSWORD="$PASS"
    fi
    . "$ROOT/deploy/distribution.sh"
    launch
)
}
if [[ "${STATION_TEST_AGENT:-}" == 1 ]]; then
    start_source_node >"$WORK/a.log" 2>&1 &
    TLS_PIDS=$!
    sleep 4
    start_peer_node >"$WORK/b.log" 2>&1 &
    TLS_PIDS="$TLS_PIDS $!"
else
    start_source_node
    sleep 4
    start_peer_node
fi
if [[ "${STATION_TEST_MANAGED:-}" == 1 ]]; then
    python3 "$ROOT/scripts/check-edge.py" "$PORT_B" "$PASS"
    if [[ "${STATION_TEST_AGENT:-}" == 1 ]]; then
        (cd "$ROOT/console/backend" && uv run python "$ROOT/scripts/check-agent.py" "$WORK" "$PASS")
    fi
    exit
fi
for _ in $(seq 1 20); do
    grep -q "node up b@localhost" "$WORK/log-a/error.log" 2>/dev/null && break
    sleep 0.5
done
grep -q "node up b@localhost" "$WORK/log-a/error.log" || die "a never logged b up"
ok "cluster formed"

say "1. a real ffmpeg source on a, a real ffmpeg fallback source on b"
ffmpeg -re -f lavfi -i "sine=frequency=440" -c:a libmp3lame -b:a 128k -f mp3 \
    -content_type audio/mpeg -ice_name "Cluster Show" \
    "icecast://source:$PASS@127.0.0.1:$PORT_A/live" > "$WORK/ffmpeg-a.log" 2>&1 &
FFMPEG_PIDS=$!
ffmpeg -re -f lavfi -i "sine=frequency=880" -c:a libmp3lame -b:a 64k -f mp3 \
    -content_type audio/mpeg -ice_name "Fallback on b" \
    "icecast://source:$PASS@127.0.0.1:$PORT_B/fb" > "$WORK/ffmpeg-b.log" 2>&1 &
FFMPEG_PIDS="$FFMPEG_PIDS $!"
sleep 4

say "2. a listener on b hears the source connected to a"
curl -s -D "$WORK/head.txt" -H "Icy-MetaData: 1" --max-time 3 \
    "http://127.0.0.1:$PORT_B/live" -o "$WORK/listener.bin" || true
grep -qi "icy-name: Cluster Show" "$WORK/head.txt" || die "b did not carry a's icy-name"
SIZE=$(wc -c < "$WORK/listener.bin" | tr -d ' ')
[[ "$SIZE" -gt 20000 ]] || die "b received only $SIZE bytes"
ok "icy-name from a, $SIZE bytes received on b"

say "3. stats agree on both nodes, listclients shows the listener's agent"
curl -s --max-time 40 "http://127.0.0.1:$PORT_B/live" > "$WORK/transition.mp3" 2>/dev/null &
STREAM_PID=$!
sleep 2
A_L=$(curl -s -u "admin:$PASS" "http://127.0.0.1:$PORT_A/admin/stats" \
      | awk '/<source mount="\/live"/,/<\/source>/' | grep -oE '<listeners>[0-9]+' | head -1)
B_L=$(curl -s -u "admin:$PASS" "http://127.0.0.1:$PORT_B/admin/stats" \
      | awk '/<source mount="\/live"/,/<\/source>/' | grep -oE '<listeners>[0-9]+' | head -1)
[[ -n "$A_L" && "$A_L" == "$B_L" ]] || die "stats disagree: a=$A_L b=$B_L"
ok "both nodes show $A_L for /live"
UA=$(curl -s -u "admin:$PASS" "http://127.0.0.1:$PORT_B/admin/listclients?mount=/live" \
     | grep -oE '<UserAgent>[^<]*' | head -1)
[[ "$UA" != "<UserAgent>Unknown" ]] || die "listclients rendered the placeholder agent"
ok "listclients on b: $UA"

say "4. kill a's mount; b's listener follows /live -> /fb (block only on a)"
FB_BEFORE=$(curl -s -u "admin:$PASS" "http://127.0.0.1:$PORT_B/admin/stats" \
            | awk '/<source mount="\/fb"/,/<\/source>/' | grep -oE '[0-9]+' | head -1)
(cd "$WORK/rel-a" && printf 'P = ice_mount:whereis_mount(<<"/live">>),\ncatch exit(P, kill),\ntimer:sleep(300).\n' \
    | ./bin/station remote_console >/dev/null 2>&1)
sleep 3
FB_AFTER=$(curl -s -u "admin:$PASS" "http://127.0.0.1:$PORT_B/admin/stats" \
           | awk '/<source mount="\/fb"/,/<\/source>/' | grep -oE '<listeners>[0-9]+' | head -1)
[[ "${FB_AFTER:-<listeners>0}" != "<listeners>0" ]] || die "no listener moved to /fb"
[[ "$FB_AFTER" != "" ]] || die "b has no /fb"
curl -s -o /dev/null "http://127.0.0.1:$PORT_A/status.xsl" || die "a did not survive its mount's crash"
ok "b moved its listener(s) to /fb (before: ${FB_BEFORE:-0}, after: $FB_AFTER); a is still up"

sleep 2
kill "$STREAM_PID" 2>/dev/null || true
wait "$STREAM_PID" || true
python3 "$ROOT/scripts/check-tone.py" "$WORK/transition.mp3" 440 880

say "5. playout (in the release) streams the music dir; a listener on b hears it"
for _ in $(seq 1 30); do
    P_B=$(curl -s -u "admin:$PASS" "http://127.0.0.1:$PORT_B/admin/stats" \
          | awk '/<source mount="\/playout"/,/<\/source>/' | grep -oE '<server_name>[^<]*' | head -1)
    [[ -n "$P_B" ]] && break
    sleep 0.5
done
[[ "$P_B" == "<server_name>playout e2e" ]] || die "node b does not see /playout from a (got: ${P_B:-none})"
ok "b sees /playout from a: $P_B"
PROG=$( (curl -s --max-time 3 "http://127.0.0.1:$PORT_B/playout" || true) | wc -c | tr -d ' ')
[[ "$PROG" -gt 5000 ]] || die "listener on b received only $PROG bytes from /playout"
ok "listener on b received $PROG bytes from /playout"
PT=$(curl -s -u "admin:$PASS" "http://127.0.0.1:$PORT_B/admin/stats" \
     | awk '/<source mount="\/playout"/,/<\/source>/' | grep -oE '<title>[^<]*' | head -1)
# Either track: the 20 s clip may already have rolled on by the time we ask.
case "$PT" in
    "<title>Playout One"|"<title>Playout Two") ;;
    *) die "playout's title not on the mount (got: ${PT:-none})" ;;
esac
ok "title on the mount: $PT"

echo
say "6. simultaneous listeners on b"
python3 "$ROOT/scripts/check-listeners.py" "$PORT_B"

say "7. stop the source node and verify registry cleanup and recovery"
(cd "$WORK/rel-a" && ./bin/station stop)
remote_count() {
    curl -fsS --max-time 3 "http://127.0.0.1:$PORT_B/status-json.xsl" |
        python3 -c 'import json,sys
sources=json.load(sys.stdin)["icestats"]["source"] or []
rows=sources if isinstance(sources,list) else [sources]
assert any(row["mount"] == "/fb" for row in rows)
print(sum(row["mount"] == "/playout" for row in rows))'
}
for _ in $(seq 1 30); do
    [[ "$(remote_count)" == "0" ]] && break
    sleep 0.5
done
[[ "$(remote_count)" == "0" ]] || die "stale playout mount after source node stopped"
start_source_node
for _ in $(seq 1 50); do
    [[ "$(remote_count)" == "1" ]] && break
    sleep 0.5
done
[[ "$(remote_count)" == "1" ]] || die "expected one playout mount after rejoin"
curl -fsS --max-time 4 "http://127.0.0.1:$PORT_B/playout" -o "$WORK/rejoin.mp3" || [[ $? == 28 ]]
python3 "$ROOT/scripts/check-tone.py" "$WORK/rejoin.mp3" 440
ok "rejoined and decoded fresh playout on b"

if [[ "${STATION_TEST_RECOVERY:-}" == 1 ]]; then
    say "8. drop distribution, rejoin, and terminate the isolated origin"
    # Keep the same test tone across track boundaries.
    cp "$WORK/music/one.flac" "$WORK/music/second.tmp"
    mv "$WORK/music/second.tmp" "$WORK/music/two.flac"
    python3 "$ROOT/scripts/check-recovery.py" "$WORK"
    start_source_node
    for _ in $(seq 1 50); do
        [[ "$(remote_count)" == "1" ]] && break
        sleep 0.5
    done
    [[ "$(remote_count)" == "1" ]] || die "missing registration after abrupt loss"
    curl -fsS --max-time 4 "http://127.0.0.1:$PORT_B/playout" -o "$WORK/fresh.mp3" || [[ $? == 28 ]]
    python3 "$ROOT/scripts/check-tone.py" "$WORK/fresh.mp3" 440

    say "9. restart the listening gateway with active listeners on both nodes"
    python3 "$ROOT/scripts/check-gateway.py" "$WORK"
    start_peer_node
    registered=0
    for _ in $(seq 1 50); do
        if curl -fsS --max-time 3 "http://127.0.0.1:$PORT_B/status-json.xsl" 2>/dev/null |
            python3 -c 'import json,sys
data=sys.stdin.read()
rows=json.loads(data)["icestats"]["source"] if data else []
rows=rows if isinstance(rows,list) else [rows]
sys.exit(sum(1 for row in rows if row and row.get("mount")=="/playout") != 1)'
        then registered=1; break; fi
        sleep 0.5
    done
    [[ "$registered" == 1 ]] || die "expected exactly one /playout after gateway restart"
    curl -fsS --max-time 4 "http://127.0.0.1:$PORT_B/playout" -o "$WORK/recovered.mp3" || [[ $? == 28 ]]
    python3 "$ROOT/scripts/check-tone.py" "$WORK/recovered.mp3" 440
fi

echo "ALL CHECKS PASSED"
