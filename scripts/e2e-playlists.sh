#!/usr/bin/env bash
# End-to-end check of playlists, in a real OS process.
#
# Boots the release once, with a <playlists> element naming two library
# roots under the temp dir, and drives everything a dashboard would: the
# JSON API with curl, and listeners on the mounts. It verifies what the
# unit tests cannot, the whole chain in one process:
#
#   1. the scanner indexes both roots, and /library/genres shows the tags
#   2. POST /playlists makes a playlist; its instance connects as a
#      SOURCE and a listener on its mount receives MP3
#   3. a second playlist, by folder, gets its own mount with different
#      audio
#   4. GET /playlists lists both, each with tracks > 0
#   5. DELETE closes that mount's listener; the other keeps streaming
#   6. an unauthorized request is 401
#
# Usage: scripts/e2e-playlists.sh
# Requires: ffmpeg, curl. Leaves logs in a temp dir printed at the end.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
# TMPDIR may carry a trailing slash (macOS's does), which would put a
# double slash into every path built on WORK: the scanner stores the
# normalised path, and a folder selector written from the other would
# match nothing.
TMP=${TMPDIR:-/tmp}
TMP=${TMP%/}
WORK=$(mktemp -d "$TMP/station-playlists.XXXXXX")
PORT=18011
API_PORT=18012
PASS=hackme
LISTEN_PIDS=""

cleanup() {
    set +e
    [[ -n "$LISTEN_PIDS" ]] && kill -9 $LISTEN_PIDS 2>/dev/null
    (cd "$WORK/rel" 2>/dev/null && ./bin/station stop >/dev/null 2>&1)
    sleep 1
    pkill -9 -f "$WORK/rel/" 2>/dev/null
    echo "logs kept in $WORK"
}
trap cleanup EXIT

say() { printf '\n== %s\n' "$*"; }
ok()  { printf '   ok: %s\n' "$*"; }
die() { printf '   FAIL: %s\n' "$*" >&2; exit 1; }

# Wait for a mount to appear in the station's own view. A mount is a
# stream that never ends, so curl is cut off by its own time limit and
# exits non-zero; only the status code it printed says whether the
# mount is there. The code is read, not curl's exit status.
mount_up() {
    local code
    for _ in $(seq 1 40); do
        code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 -r 0-0 "http://127.0.0.1:$PORT/$1" 2>/dev/null || true)
        case "$code" in 200|206) return 0 ;; esac
        sleep 0.5
    done
    return 1
}

# The station's answer for a mount's path: 404 once the mount is gone.
# Read by the status code, for the reason mount_up gives.
mount_code() {
    curl -s -o /dev/null -w '%{http_code}' --max-time 2 "http://127.0.0.1:$PORT/$1" 2>/dev/null || true
}

# tracks of the named playlist, from the body of the last GET /playlists
json_tracks() {
    python3 - "$1" "$WORK/api-body.json" <<'PY'
import json, sys
name, path = sys.argv[1], sys.argv[2]
for p in json.load(open(path)):
    if p["name"] == name:
        print(p["tracks"]); break
else:
    print(0)
PY
}

# An MPEG audio frame sync somewhere in the file.
has_mp3() {
    python3 - "$1" <<'PY'
import sys
data = open(sys.argv[1], "rb").read()
sys.exit(0 if b"\xff\xfb" in data[:200000] or b"\xff\xf3" in data[:200000] or b"\xff\xf2" in data[:200000] else 1)
PY
}

for tool in ffmpeg curl; do
    command -v "$tool" >/dev/null || die "$tool is required"
done

# A request to the API: method, path, [body]. Prints the status code and
# leaves the body in $WORK/api-body.json.
api() {
    local method=$1 path=$2 body=${3:-}
    curl -s -o "$WORK/api-body.json" -w '%{http_code}' --max-time 10 -X "$method" \
        -H "Authorization: Bearer $PASS" -H "Content-Type: application/json" \
        ${body:+--data "$body"} "http://127.0.0.1:$API_PORT$path"
}
# api_status METHOD PATH: the code without the bearer token. Every
# request is bounded: one to a port that never answers must fail, not
# hold the script.
api_status() {
    curl -s -o /dev/null -w '%{http_code}' --max-time 5 -X "$1" "http://127.0.0.1:$API_PORT$2"
}
# The value of a key in the body, for a list of one-line JSON objects.
json_num() { grep -oE "\"$1\": *[0-9]+" "$WORK/api-body.json" | head -1 | grep -oE '[0-9]+$'; }

say "build the release"
(cd "$ROOT" && rebar3 as prod release >/dev/null)
# The daemon and relx control VM must start with the same test cookie.
export HOME="$WORK/home"
mkdir -m 700 "$HOME"
(umask 077; python3 -c 'import secrets; print(secrets.token_hex(24))' > "$HOME/.erlang.cookie")
cp -r "$ROOT/_build/prod/rel/station" "$WORK/rel"
sed -i.bak "s/^-sname .*/-sname testplaylists@localhost/" "$WORK/rel"/releases/*/vm.args

say "two library roots, generated, with distinct tags"
mkdir -p "$WORK/lib/ost" "$WORK/lib/ambient" "$WORK/log" "$WORK/webroot" "$WORK/admin"
# Tones of different frequencies: a test comparing two streams needs two
# different sounds, and a tag alone does not make the audio differ.
ffmpeg -hide_banner -loglevel error -f lavfi -i "sine=frequency=440:duration=20" \
    -metadata artist="Orchestra" -metadata album="OST One" -metadata genre="Soundtrack" \
    -c:a flac "$WORK/lib/ost/01.flac"
ffmpeg -hide_banner -loglevel error -f lavfi -i "sine=frequency=660:duration=20" \
    -metadata artist="Orchestra" -metadata album="OST One" -metadata genre="Soundtrack" \
    -c:a flac "$WORK/lib/ost/02.flac"
ffmpeg -hide_banner -loglevel error -f lavfi -i "sine=frequency=880:duration=20" \
    -metadata artist="Calm" -metadata album="Ambience" -metadata genre="Ambient" \
    -c:a flac "$WORK/lib/ambient/01.flac"

say "config: the Icecast port and the playlists API on their own port"
cat > "$WORK/node.xml" <<XML
<icecast>
    <hostname>radio.example.com</hostname>
    <location>Earth</location>
    <admin>icemaster@radio.example.com</admin>
    <limits><clients>100</clients><sources>10</sources></limits>
    <authentication>
        <source-password>$PASS</source-password>
        <relay-password>$PASS</relay-password>
        <admin-user>admin</admin-user>
        <admin-password>$PASS</admin-password>
    </authentication>
    <listen-socket><port>$PORT</port><bind-address>127.0.0.1</bind-address></listen-socket>
    <paths><logdir>$WORK/log</logdir><webroot>$WORK/webroot</webroot>
        <adminroot>$WORK/admin</adminroot></paths>
    <logging><accesslog>access.log</accesslog><errorlog>error.log</errorlog>
        <loglevel>4</loglevel></logging>
    <playlists>
        <port>$API_PORT</port>
        <bind>127.0.0.1</bind>
        <dir>$WORK/playlists</dir>
        <library>
            <root>$WORK/lib/ost</root>
            <root>$WORK/lib/ambient</root>
        </library>
    </playlists>
</icecast>
XML

start_station() {
    say "boot the station"
    # Stdio away from the script's: the daemon is watched by heart, which
    # would otherwise hold this script's pipes open past its exit.
    (cd "$WORK/rel" && ICE_CONFIG="$WORK/node.xml" \
        PLAYOUT_URL="http://127.0.0.1:$PORT" PLAYOUT_PASSWORD="$PASS" \
        PLAYOUT_ADMIN_PASSWORD="$PASS" PLAYOUT_SCAN_MS=1000 \
        ./bin/station daemon </dev/null >/dev/null 2>&1)
    for _ in $(seq 1 40); do
        api_status GET /playlists >/dev/null 2>&1 && break
        sleep 0.5
    done
    [[ "$(api_status GET /playlists)" == "401" ]] || die "the API is not answering on $API_PORT"
    ok "API up"
}
start_station

say "1. the scanner indexes both roots: /library/genres shows the tags"
for _ in $(seq 1 40); do
    [[ "$(api GET /library/genres)" == "200" ]] && grep -q ambient "$WORK/api-body.json" && break
    sleep 0.5
done
grep -q '"soundtrack"' "$WORK/api-body.json" || die "genres: $(cat "$WORK/api-body.json")"
grep -q '"ambient"' "$WORK/api-body.json" || die "genres: $(cat "$WORK/api-body.json")"
ok "genres: $(cat "$WORK/api-body.json")"

say "2. POST /playlists: a playlist by genre, and a listener on its mount"
[[ "$(api POST /playlists '{"name":"ost","order":"sorted","entries":[{"type":"genre","value":"Soundtrack"}]}')" == "201" ]] \
    || die "POST ost: $(cat "$WORK/api-body.json")"
mount_up ost || die "mount /ost never appeared"
curl -s --max-time 4 "http://127.0.0.1:$PORT/ost" -o "$WORK/ost.bin" &
LISTEN_PIDS=$!
sleep 4; wait $LISTEN_PIDS 2>/dev/null || true; LISTEN_PIDS=""
OST_SIZE=$(wc -c < "$WORK/ost.bin" | tr -d ' ')
[[ "$OST_SIZE" -gt 20000 ]] || die "/ost received only $OST_SIZE bytes"
has_mp3 "$WORK/ost.bin" || die "/ost is not MP3"
ok "/ost streaming, $OST_SIZE bytes of MP3"

say "3. a second playlist by folder, on its own mount, with different audio"
[[ "$(api POST /playlists '{"name":"calm","entries":[{"type":"folder","value":"'"$WORK"'/lib/ambient"}]}')" == "201" ]] \
    || die "POST calm: $(cat "$WORK/api-body.json")"
mount_up calm || die "mount /calm never appeared"
curl -s --max-time 4 "http://127.0.0.1:$PORT/calm" -o "$WORK/calm.bin" &
LISTEN_PIDS=$!
sleep 4; wait $LISTEN_PIDS 2>/dev/null || true; LISTEN_PIDS=""
CALM_SIZE=$(wc -c < "$WORK/calm.bin" | tr -d ' ')
[[ "$CALM_SIZE" -gt 20000 ]] || die "/calm received only $CALM_SIZE bytes"
cmp -s "$WORK/ost.bin" "$WORK/calm.bin" && die "/ost and /calm carry the same audio"
ok "/calm streaming, $CALM_SIZE bytes, different from /ost"

say "Scheduled midnight replacement keeps a continuous listener on /ost"
cat > "$WORK/schedule.json" <<'JSON'
{"playlist":"ost","timezone":"UTC","daily":[
    {"start":"00:00","order":"shuffle","entries":[{"type":"genre","value":"Ambient"}]},
    {"start":"12:00","order":"sorted","entries":[{"type":"genre","value":"Soundtrack"}]}
]}
JSON
# Restart the timer with an injected instant without changing the host clock.
run_timer() {
    STATION_ADMIN_PASSWORD="$PASS" python3 - "$1" "$ROOT/scripts/station-schedule.py" \
        "$WORK/schedule.json" --port "$API_PORT" --apply <<'PY'
import datetime as dt
import runpy
import sys
at = dt.datetime.fromisoformat(sys.argv[1])
sys.argv = sys.argv[2:]
runpy.run_path(sys.argv[0])["main"](at)
PY
}
curl -s --max-time 26 "http://127.0.0.1:$PORT/ost" -o "$WORK/slot.mp3" &
LISTEN_PIDS=$!
sleep 1
run_timer 2026-12-31T23:59:00+00:00 | grep -F '12:00 already selected'
run_timer 2027-01-01T00:00:00+00:00 | grep -F '00:00 1 tracks (applied)'
run_timer 2027-01-01T00:01:00+00:00 | grep -F '00:00 already selected'
result=0
wait "$LISTEN_PIDS" || result=$?
[[ "$result" == 28 ]] || die "listener closed before the scheduled capture ended"
LISTEN_PIDS=""
python3 "$ROOT/scripts/check-tone.py" "$WORK/slot.mp3" 440 880
if [[ "${PLAYOUT_CROSSFADE_MS:-0}" -ge 500 ]]; then
    python3 "$ROOT/scripts/check-overlap.py" "$WORK/slot.mp3"
fi
[[ "$(api PUT /playlists/ost '{"name":"ost","order":"sorted","entries":[{"type":"genre","value":"Soundtrack"}]}')" == "200" ]] || die "restore soundtrack"

say "4. GET /playlists lists both, each with tracks"
[[ "$(api GET /playlists)" == "200" ]] || die "GET /playlists: $(cat "$WORK/api-body.json")"
for name in ost calm; do
    grep -q "\"name\":\"$name\"" "$WORK/api-body.json" || die "$name is not listed: $(cat "$WORK/api-body.json")"
done
OST_TRACKS=$(json_tracks ost); CALM_TRACKS=$(json_tracks calm)
[[ "$OST_TRACKS" -ge 2 && "$CALM_TRACKS" -ge 1 ]] || die "tracks: ost=$OST_TRACKS calm=$CALM_TRACKS"
ok "ost has $OST_TRACKS tracks, calm has $CALM_TRACKS"

say "5. DELETE one: its listener is closed, the other keeps streaming"
# a long-lived listener on each mount, so one can be watched closing
curl -s --max-time 30 "http://127.0.0.1:$PORT/ost" -o "$WORK/ost-live.bin" &
OST_LISTENER=$!
curl -s --max-time 30 "http://127.0.0.1:$PORT/calm" -o "$WORK/calm-live.bin" &
CALM_LISTENER=$!
LISTEN_PIDS="$OST_LISTENER $CALM_LISTENER"
sleep 2
[[ "$(api DELETE /playlists/ost)" == "204" ]] || die "DELETE ost: $(cat "$WORK/api-body.json")"
# /ost's listener is closed by the server (or handed to a fallback; none is configured)
for _ in $(seq 1 20); do
    kill -0 $OST_LISTENER 2>/dev/null || break
    sleep 0.5
done
kill -0 $OST_LISTENER 2>/dev/null && die "/ost's listener was not closed"
ok "/ost's listener closed"
[[ "$(mount_code ost)" == "404" ]] || die "/ost is still served"
kill -0 $CALM_LISTENER 2>/dev/null || die "/calm's listener was closed too"
BEFORE=$(wc -c < "$WORK/calm-live.bin" | tr -d ' ')
sleep 3
kill -0 $CALM_LISTENER 2>/dev/null || die "/calm's listener was closed while streaming"
AFTER=$(wc -c < "$WORK/calm-live.bin" | tr -d ' ')
[[ "$AFTER" -gt "$BEFORE" ]] || die "/calm stopped: $BEFORE then $AFTER bytes"
ok "/calm kept streaming ($BEFORE -> $AFTER bytes)"
kill $CALM_LISTENER 2>/dev/null || true; LISTEN_PIDS=""

say "8. a live mount reports playing, its listeners, and its title"
# a listener of our own on /calm: the earlier ones have ended by now
curl -s --max-time 30 "http://127.0.0.1:$PORT/calm" -o "$WORK/calm-live.bin" &
CALM_LISTENER=$!
LISTEN_PIDS="$CALM_LISTENER"
sleep 2
[[ "$(api GET /playlists)" == "200" ]] || die "GET /playlists"
python3 - "$WORK/api-body.json" <<'PY' || die "calm is not reported as playing, with a listener and a title"
import json, sys
p = [x for x in json.load(open(sys.argv[1])) if x["name"] == "calm"][0]
assert p["status"] == "playing", p
assert p["listeners"] >= 1, p
assert p["now"] and p["now"]["title"], p
PY
ok "calm: playing, with a listener and a title"
say "temporarily disconnect the other library root while /calm is live"
wait_for_genres() {
    for _ in $(seq 1 30); do
        [[ "$(api GET /library/genres)" == "200" ]] || die "library service unavailable"
        grep -q '"ambient"' "$WORK/api-body.json" || die "healthy root disappeared"
        if grep -q '"soundtrack"' "$WORK/api-body.json"; then
            [[ "$1" == online ]] && return 0
        else
            [[ "$1" == missing ]] && return 0
        fi
        sleep 0.25
    done
    die "scanner did not observe $1 root"
}
wait_for_genres online
mv "$WORK/lib/ost" "$WORK/unmounted"
wait_for_genres missing
before=$(wc -c < "$WORK/calm-live.bin")
sleep 2
after=$(wc -c < "$WORK/calm-live.bin")
[[ "$after" -gt "$before" ]] || die "listener stalled during scan failure"
mv "$WORK/unmounted" "$WORK/lib/ost"
wait_for_genres online
sleep 2
[[ "$(wc -c < "$WORK/calm-live.bin")" -gt "$after" ]] || die "listener stalled after recovery"
kill -0 "$CALM_LISTENER" || die "listener disconnected during scan failure"
kill "$CALM_LISTENER" 2>/dev/null || true; LISTEN_PIDS=""
wait "$CALM_LISTENER" || true
tail -c "+$((before + 1))" "$WORK/calm-live.bin" > "$WORK/during-scan.mp3"
python3 "$ROOT/scripts/check-tone.py" "$WORK/during-scan.mp3" 880

say "9. the roots are runtime state: read, and a bad one refused"
[[ "$(api GET /library/roots)" == "200" ]] || die "GET /library/roots"
grep -q "$(basename "$WORK")" "$WORK/api-body.json" || die "the configured roots were not seeded: $(cat "$WORK/api-body.json")"
[[ "$(api PUT /library/roots '{"roots":["/no/such/dir"]}')" == "400" ]] || die "a root that is not a directory was accepted"
[[ "$(api GET /library/roots)" == "200" ]] || die "GET /library/roots after a refused change"
grep -q "$(basename "$WORK")" "$WORK/api-body.json" || die "a refused change altered the roots"
ok "roots seeded from the config; a bad root refused, the roots unchanged"

say "10. a file is deleted into the trash, audited, and restored"
REF="$WORK/lib/ambient/01.flac"
ENC=$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$REF")
[[ "$(api GET /library/tracks)" == "200" ]] || die "GET /library/tracks"
BEFORE=$(grep -o '"ref"' "$WORK/api-body.json" | wc -l | tr -d ' ')
[[ "$(api DELETE "/library/tracks/$ENC")" == "200" ]] || die "DELETE the file: $(cat "$WORK/api-body.json")"
ID=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["id"])' "$WORK/api-body.json")
[[ -n "$ID" ]] || die "DELETE answered no id"
[[ ! -e "$REF" ]] || die "the file is still in the library"
[[ "$(api GET /trash)" == "200" ]] || die "GET /trash"
grep -q "$ID" "$WORK/api-body.json" || die "the file is not in the trash: $(cat "$WORK/api-body.json")"
# the index follows the file on the next scan, not at once: wait for it
for _ in $(seq 1 20); do
    [[ "$(api GET /library/tracks)" == "200" ]] || die "GET /library/tracks after the delete"
    AFTER=$(grep -o '"ref"' "$WORK/api-body.json" | wc -l | tr -d ' ')
    [[ "$AFTER" -eq "$((BEFORE - 1))" ]] && break
    sleep 0.5
done
[[ "$AFTER" -eq "$((BEFORE - 1))" ]] || die "the library still lists the file after 10 s: $BEFORE then $AFTER"
[[ "$(api GET "/audit?limit=5")" == "200" ]] || die "GET /audit"
python3 - "$WORK/api-body.json" "$REF" <<'PY' || die "the delete is not the newest audit row"
import json, sys
row = json.load(open(sys.argv[1]))[0]
assert row["action"] == "delete", row
assert row["target"] == sys.argv[2], row
PY
[[ "$(api POST "/trash/$ID/restore" '')" == "204" ]] || die "restore: $(cat "$WORK/api-body.json")"
[[ -e "$REF" ]] || die "the file did not come back"
ok "deleted to the trash ($ID), audited, and restored"

say "11. the error log is served by its tail"
[[ "$(api GET "/logs?limit=5")" == "200" ]] || die "GET /logs"
python3 -c 'import json,sys; rows=json.load(open(sys.argv[1])); assert 0 < len(rows) <= 5, rows' "$WORK/api-body.json" \
    || die "GET /logs did not answer 1 to 5 lines: $(cat "$WORK/api-body.json")"
ok "the log's last lines are served"

say "6. without the token, every route is 401"
[[ "$(api_status GET /playlists)" == "401" ]] || die "GET /playlists without a token was not 401"
[[ "$(api_status POST /playlists)" == "401" ]] || die "POST /playlists without a token was not 401"
[[ "$(api_status GET /library/genres)" == "401" ]] || die "GET /library/genres without a token was not 401"
ok "401 on all three"

say "7. a wrong name is refused, and so is a duplicate"
[[ "$(api POST /playlists '{"name":"Not Allowed","entries":[]}')" == "400" ]] || die "a bad name was accepted"
[[ "$(api POST /playlists '{"name":"calm","entries":[]}')" == "409" ]] || die "a duplicate was accepted"
ok "400 and 409"

say "restart with a warm index and verify unchanged files need no probes"
# Allow the restored file to age past the filesystem timestamp bucket
# and one complete scan before stopping the first VM.
sleep 3
[[ -s "$WORK/playlists/playout-tags.cache" ]] || die "missing tag index"
(cd "$WORK/rel" && ./bin/station stop)
mkdir "$WORK/no-probes"
cat > "$WORK/no-probes/ffprobe" <<'PROBE'
#!/bin/sh
echo probe >> "$PROBE_LOG"
exit 1
PROBE
chmod 700 "$WORK/no-probes/ffprobe"
export PROBE_LOG="$WORK/probes.log"
PATH="$WORK/no-probes:$PATH" start_station
mount_up calm || die "no /calm after restart"
[[ "$(api GET /playlists)" == "200" && "$(json_tracks calm)" == 1 ]] || die "missing persisted playlist"
curl -fs --max-time 4 "http://127.0.0.1:$PORT/calm" -o "$WORK/restart.mp3" || [[ $? == 28 ]]
python3 "$ROOT/scripts/check-tone.py" "$WORK/restart.mp3" 880
[[ ! -e "$PROBE_LOG" ]] || die "warm restart probed unchanged files"
[[ "$(api GET /library/genres)" == "200" ]] && grep -q ambient "$WORK/api-body.json" || die "lost cached genre"

printf '\nall checks passed\n'
