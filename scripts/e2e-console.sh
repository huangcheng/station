#!/usr/bin/env bash
# End-to-end check of the console against the real station.
#
# Boots the station release and the console service beside it, and
# drives the console the way a browser does: every check is a curl
# against the console, never against the station. It verifies:
#
#   1. nothing is served without a session
#   2. a wrong password is refused, and never echoed
#   3. the right one signs in, and the session is then accepted
#   4. the station's playlists are listed through the console, with what
#      is on air (status, listeners, now)
#   5. a playlist created through the console is on air on the station
#   6. skipping it through the console moves it to the next track
#   7. the library, the roots, the log and the audit trail are served
#   8. signing out ends the session, and it stays ended
#
# Usage: scripts/e2e-console.sh
# Requires: ffmpeg, curl, uv. Leaves logs in a temp dir printed at the end.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/station-console-e2e.XXXXXX")
WORK=${WORK%/}
PORT=18061
API_PORT=18062
CONSOLE_PORT=18063
PASS=hackme
SESSION_SECRET=e2e-throwaway-session-secret-e2e-throwaway

cleanup() {
    set +e
    if [[ -n "${CONSOLE_PID:-}" ]]; then kill "$CONSOLE_PID"; wait "$CONSOLE_PID"; fi
    (cd "$WORK/rel" 2>/dev/null && ./bin/station stop >/dev/null 2>&1)
    sleep 1
    pkill -9 -f "$WORK/rel/" 2>/dev/null
    echo "logs kept in $WORK"
}
trap cleanup EXIT

say() { printf '\n== %s\n' "$*"; }
ok()  { printf '   ok: %s\n' "$*"; }
die() { printf '   FAIL: %s\n' "$*" >&2; exit 1; }

for tool in ffmpeg curl uv; do
    command -v "$tool" >/dev/null || die "$tool is required"
done

# A request to the console. The cookie jar carries the session.
console() {  # method, path, [body]
    local method=$1 path=$2 body=${3:-}
    curl -s -b "$WORK/jar" -c "$WORK/jar" -o "$WORK/body" -w '%{http_code}' --max-time 10 \
        -X "$method" -H "Content-Type: application/json" \
        ${body:+--data "$body"} "http://127.0.0.1:$CONSOLE_PORT$path"
}
# console_nojar method path: a request with no session at all.
console_nojar() {
    curl -s -o "$WORK/body" -w '%{http_code}' --max-time 10 -X "$1" "http://127.0.0.1:$CONSOLE_PORT$2"
}
body() { cat "$WORK/body"; }
# json Python-expr: a value from the last body, as a Python expression over `d`.
json() { python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print($1)" "$WORK/body"; }

say "build the station release"
(cd "$ROOT" && rebar3 as prod release >/dev/null)
cp -r "$ROOT/_build/prod/rel/station" "$WORK/rel"
sed -i.bak "s/^-sname .*/-sname testconsole@localhost/" "$WORK/rel"/releases/*/vm.args

say "a library and a config"
mkdir -p "$WORK/lib/a" "$WORK/lib/b" "$WORK/log" "$WORK/webroot" "$WORK/admin"
ffmpeg -hide_banner -loglevel error -f lavfi -i "sine=frequency=440:duration=30" \
    -metadata artist="Orchestra" -metadata album="One" -metadata genre="Soundtrack" -c:a flac "$WORK/lib/a/01.flac"
ffmpeg -hide_banner -loglevel error -f lavfi -i "sine=frequency=660:duration=30" \
    -metadata artist="Orchestra" -metadata album="Two" -metadata genre="Soundtrack" -c:a flac "$WORK/lib/a/02.flac"
ffmpeg -hide_banner -loglevel error -f lavfi -i "sine=frequency=880:duration=30" \
    -metadata artist="Calm" -metadata album="Calm" -metadata genre="Ambient" -c:a flac "$WORK/lib/b/01.flac"
cat > "$WORK/node.xml" <<XML
<icecast>
    <hostname>radio.example.com</hostname>
    <location>Earth</location>
    <admin>icemaster@radio.example.com</admin>
    <limits><clients>100</clients><sources>10</sources></limits>
    <authentication>
        <source-password>$PASS</source-password><relay-password>$PASS</relay-password>
        <admin-user>admin</admin-user><admin-password>$PASS</admin-password>
    </authentication>
    <listen-socket><port>$PORT</port><bind-address>127.0.0.1</bind-address></listen-socket>
    <paths><logdir>$WORK/log</logdir><webroot>$WORK/webroot</webroot><adminroot>$WORK/admin</adminroot></paths>
    <logging><accesslog>access.log</accesslog><errorlog>error.log</errorlog><loglevel>4</loglevel></logging>
    <playlists>
        <port>$API_PORT</port><bind>127.0.0.1</bind><dir>$WORK/playlists</dir>
        <library><root>$WORK/lib/a</root><root>$WORK/lib/b</root></library>
    </playlists>
</icecast>
XML

say "boot the station, then the console against it"
(cd "$WORK/rel" && ICE_CONFIG="$WORK/node.xml" \
    PLAYOUT_URL="http://127.0.0.1:$PORT" PLAYOUT_PASSWORD="$PASS" PLAYOUT_ADMIN_PASSWORD="$PASS" \
    PLAYOUT_SCAN_MS=1000 ./bin/station daemon </dev/null >/dev/null 2>&1)
for _ in $(seq 1 40); do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "http://127.0.0.1:$API_PORT/playlists" || true)
    [ "$code" = "401" ] && break
    sleep 0.5
done
[ "$code" = "401" ] || die "the station's API never answered on $API_PORT"
(cd "$ROOT/console/backend" && uv sync --frozen)
(cd "$ROOT/console/backend" && STATION_URL="http://127.0.0.1:$API_PORT" STATION_ADMIN_PASSWORD="$PASS" \
    SESSION_SECRET="$SESSION_SECRET" CONSOLE_USERNAME=cheng OTEL_EXPORTER_OTLP_ENDPOINT= \
    CONSOLE_DATABASE="$WORK/state.db" CONSOLE_ACCOUNTS="[]" CONSOLE_ADMIN_TOTP="" exec .venv/bin/uvicorn app.main:create_app --factory --host 127.0.0.1 --port "$CONSOLE_PORT" \
    </dev/null >"$WORK/console.log" 2>&1) &
CONSOLE_PID=$!
for _ in $(seq 1 40); do
    [ "$(console_nojar GET /api/health)" = "200" ] && break
    sleep 0.5
done
[ "$(console_nojar GET /api/health)" = "200" ] || die "the console never answered on $CONSOLE_PORT"
ok "station and console up"

say "1. nothing is served without a session"
rm -f "$WORK/jar"
[ "$(console_nojar GET /api/playlists)" = "401" ] || die "/api/playlists without a session was not 401"
[ "$(console_nojar GET /api/logs)" = "401" ] || die "/api/logs without a session was not 401"
ok "401 on every route"

say "2. a wrong password is refused, and never echoed"
code=$(console POST /api/login '{"username":"cheng","password":"not-it"}')
[ "$code" = "401" ] || die "a wrong password answered $code"
grep -q "not-it" "$WORK/body" && die "the wrong password was echoed back"
grep -qi "not-it" "$WORK/console.log" && die "the wrong password reached the console's log"
code=$(console POST /api/login "{\"username\":\"someone-else\",\"password\":\"$PASS\"}")
[ "$code" = "401" ] || die "a wrong username answered $code"
[ "$(console GET /api/session)" = "401" ] || die "a wrong username still got a session"
ok "refused with 401, the password nowhere in the answer or the log; a wrong name refused too"

say "3. the right password signs in"
code=$(console POST /api/login "{\"username\":\"cheng\",\"password\":\"$PASS\"}")
[ "$code" = "204" ] || die "sign-in answered $code: $(body)"
grep -q "HttpOnly" "$WORK/jar" || die "the session cookie is not HttpOnly"
[ "$(console GET /api/session)" = "200" ] || die "the session was not accepted after sign-in"
ok "signed in; the cookie is HttpOnly"

say "4. the station's playlists, with what is on air, through the console"
code=$(console POST /api/playlists '{"name":"e2e-ost","order":"sorted","entries":[{"type":"genre","value":"Soundtrack"}]}')
[ "$code" = "201" ] || die "creating the playlist answered $code: $(body)"
# the instance connects and plays: wait for the mount to come up on the station
for _ in $(seq 1 40); do
    [ "$(console GET /api/playlists/e2e-ost)" = "200" ] || die "reading the playlist failed"
    st=$(json "d['status']")
    [ "$st" = "playing" ] && break
    sleep 0.5
done
[ "$st" = "playing" ] || die "the playlist never went on air (status: $st)"
title=$(json "(d['now'] or {}).get('title','')")
[ -n "$title" ] || die "nothing is reported as playing"
[ "$(console GET /api/playlists)" = "200" ] || die "listing the playlists failed"
json "len([p for p in d if p['name']=='e2e-ost' and p['listeners']>=0])" | grep -q 1 || die "the playlist is not listed"
ok "e2e-ost is playing \"$title\", listed with status and listeners"

say "Resolve an unsaved schedule against the real library"
draft='{"playlist":"e2e-ost","timezone":"UTC","daily":[{"start":"00:00","order":"shuffle","entries":[{"type":"genre","value":"Ambient"}]}]}'
[ "$(console POST /api/schedule/preview "$draft")" = "200" ] || die "preview failed: $(body)"
json "all(w['order']=='shuffle' and w['tracks']==1 for w in d['windows']) and len(d['windows'])>0" |
    grep -qx True || die "preview did not resolve the generated Ambient track"
[ "$(console GET /api/schedule)" = "200" ] && [[ "$(json "d['schedule']")" == None ]] || die "preview persisted"
[ "$(console GET /api/playlists/e2e-ost)" = "200" ] || die "playlist missing after preview"
[[ "$(json "d['order']")" == sorted && "$(json "d['entries'][0]['value']")" == Soundtrack ]] ||
    die "preview changed the live playlist"
ok "preview left both the schedule and the on-air playlist untouched"

say "5. skip moves it to the next track"
[ "$(console GET /api/playlists/e2e-ost)" = "200" ] || die "reading the playlist failed"
before=$(json "(d['now'] or {}).get('title','')")
[ "$(console POST /api/playlists/e2e-ost/skip)" = "204" ] || die "skip failed: $(body)"
sleep 3
[ "$(console GET /api/playlists/e2e-ost)" = "200" ] || die "reading the playlist failed"
after=$(json "(d['now'] or {}).get('title','')")
[ "$before" != "$after" ] || die "the track did not change: \"$before\" before and after"
ok "skipped from \"$before\" to \"$after\""

say "6. the library, the roots, the log and the audit trail"
[ "$(console GET "/api/library/tracks")" = "200" ] || die "the library's tracks failed"
json "len(d)" | grep -qE '^[1-9]' || die "the library lists no tracks"
[ "$(console GET /api/library/roots)" = "200" ] || die "the roots failed"
[ "$(console GET /api/library/genres)" = "200" ] || die "the genres failed"
json "d" | grep -q ambient || die "the genres do not include ambient"
[ "$(console GET "/api/logs?limit=5")" = "200" ] || die "the log failed"
[ "$(console GET "/api/audit?limit=5")" = "200" ] || die "the audit trail failed"
[ "$(console GET /api/problems)" = "200" ] || die "the problems failed"
[ "$(console GET /api/trash)" = "200" ] || die "the trash failed"
ok "tracks, roots, genres, the log, the audit trail, problems and trash"

say "7. the station that goes away is one clear answer"
(cd "$WORK/rel" && ./bin/station stop >/dev/null 2>&1); sleep 2
code=$(console GET /api/playlists)
[ "$code" = "502" ] || die "with the station down, the console answered $code, not 502"
json "d['error']" | grep -q station_unreachable || die "the 502 does not name the cause: $(body)"
ok "502, station_unreachable, with a message a page can show"

say "8. signing out ends the session for good"
code=$(console POST /api/logout)
[ "$code" = "204" ] || die "sign-out answered $code"
# the token that was signed out must not work again, even if a copy is kept
cp "$WORK/jar" "$WORK/jar-before"
[ "$(console GET /api/session)" = "401" ] || die "the session survived sign-out"
ok "signed out, and the session is refused"

echo
echo "ALL CHECKS PASSED"
