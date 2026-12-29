#!/usr/bin/env bash
# Live relup proof: build 0.1.0, boot it, patch to 0.1.1 while it streams.
set -euo pipefail
cd -P "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/station-upgrade.XXXXXXXX")
node= epmd=
stop() {
    [[ -n "$1" ]] || return 0
    kill "$1" 2>/dev/null || true
    wait "$1" 2>/dev/null || true
}
trap 'stop "$node"; stop "$epmd"; rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

mkdir -p "$tmp"/{home,install,project}
# A test-only cookie so bin/station eval/upgrade can reach the node.
echo "stationupgradetest" > "$tmp/home/.erlang.cookie" && chmod 0600 "$tmp/home/.erlang.cookie"
cp -RL apps deploy scripts rebar.config rebar.lock "$tmp/project/"
cp -R include "$tmp/project/" 2>/dev/null || true
cd "$tmp/project"
# Private node name, port and log dir so the test never touches a real station.
sed -i.bak "s/^-sname .*/-sname station_up_$$@localhost/" apps/ice/config/vm.args && rm -f apps/ice/config/vm.args.bak

# A test-only 8000-port station config, on a temp port, in the work tree.
port=$(env -i PATH="$PATH" erl -noshell -eval '{ok, S} = gen_tcp:listen(0, [{ip, {127,0,0,1}}]), {ok, P} = inet:port(S), io:format("~B", [P]), halt().')
sed -i.bak "s|<port>8000</port>|<port>$port</port>|" "$tmp/project/apps/ice/config/icecast.xml" && rm -f "$tmp/project/apps/ice/config/icecast.xml.bak"
# A silent no-op here would point the test at a real station on 8000.
grep -q "<port>$port</port>" "$tmp/project/apps/ice/config/icecast.xml"
sed -i.bak "s|<hostname>.*</hostname>|<hostname>localhost</hostname>|" "$tmp/project/apps/ice/config/icecast.xml" && rm -f "$tmp/project/apps/ice/config/icecast.xml.bak"
sed -i.bak "s|<logdir>.*</logdir>|<logdir>$tmp/log</logdir>|" "$tmp/project/apps/ice/config/icecast.xml" && rm -f "$tmp/project/apps/ice/config/icecast.xml.bak"
mkdir -p "$tmp/log"

run=(env -i PATH="$PATH" HOME="$tmp/home" TMPDIR="$tmp" REBAR_OFFLINE=1
     ICE_CONFIG="$tmp/project/apps/ice/config/icecast.xml"
     RELEASE_ROOT="$tmp/install" ERL_EPMD_ADDRESS=127.0.0.1
     ERL_AFLAGS="-start_epmd false -kernel inet_dist_use_interface {127,0,0,1}")
ports=$("${run[@]}" erl -noshell -eval '
    Port = fun() -> {ok, S} = gen_tcp:listen(0, [{ip, {127,0,0,1}}]), {ok, P} = inet:port(S), P end,
    io:format("~B ~B", [Port(), Port()]), halt().')
read -r epmd_port _ <<< "$ports"
run+=(ERL_EPMD_PORT="$epmd_port")

probe() {
    printf '%s\n' '-module(station_probe).' '-export([revision/0]).' "revision() -> $1." > apps/ice/src/station_probe.erl
}
probe baseline
"${run[@]}" ./scripts/build-release.sh
tar -xzf _build/releases/station-0.1.0.tar.gz -C "$tmp/install"
probe patched
before=$(cksum rebar.config apps/ice/src/ice.app.src apps/ice_ext/src/ice_ext.app.src apps/playout/src/playout.app.src)
"${run[@]}" ./scripts/prepare-upgrade.sh 0.1.1
[[ $(cksum rebar.config apps/ice/src/ice.app.src apps/ice_ext/src/ice_ext.app.src apps/playout/src/playout.app.src) == "$before" ]]

"${run[@]}" epmd -address 127.0.0.1 -port "$epmd_port" &
epmd=$!
for _ in $(seq 1 40); do "${run[@]}" epmd -port "$epmd_port" -names >/dev/null 2>&1 && break; sleep 0.25; done
"${run[@]}" epmd -port "$epmd_port" -names >/dev/null 2>&1 || { echo "epmd never came up on port $epmd_port."; exit 1; }
bin="$tmp/install/bin/station"
query() { "${run[@]}" "$bin" eval "$1"; }
start() {
    "${run[@]}" "$bin" foreground > "$tmp/foreground.log" 2>&1 &
    node=$!
    for _ in $(seq 1 40); do
        kill -0 "$node" 2>/dev/null || break
        if [[ -f "$tmp/home/.erlang.cookie" && $(query 'is_pid(whereis(ice_sup)).' 2>/dev/null) == true ]]; then
            return
        fi
        sleep 0.25
    done
    cat "$tmp/foreground.log" >&2
    exit 1
}

start
[[ $(query 'station_probe:revision().') == baseline ]]
sup=$(query 'whereis(ice_sup).')

# A real source and a listener stay connected across the relup; the listener
# must keep receiving bytes. The client is an external process, not a hook.
erlc -o "$tmp" scripts/lib/station_stream_client.erl >/dev/null
"${run[@]}" erl -noshell -pa "$tmp" -eval "station_stream_client:start($port, \"/stream\", \"$tmp/count\")." \
    > "$tmp/stream.log" 2>&1 &
stream_pid=$!
trap 'stop "$node"; stop "$epmd"; stop "$stream_pid"; rm -rf "$tmp"' EXIT
# Mount names are binaries in the registry.
mounted() { [[ $(query 'is_pid(ice_mount_registry:whereis(<<"/stream">>)).') == true ]]; }
for _ in $(seq 1 40); do mounted && break; sleep 0.25; done
mounted || { echo "Source never mounted."; cat "$tmp/stream.log" >&2; exit 1; }

# A source's ice-title is the station name, not the song. A StreamTitle
# frame exists only once the song is set, so set it now, through the real
# admin route a client would use.
meta_count() { local c; c=$(cat "$tmp/count.meta" 2>/dev/null) || c=; printf '%s' "${c:-0}"; }
"${run[@]}" erl -noshell -eval '
  {ok, S} = gen_tcp:connect({127, 0, 0, 1}, '"$port"', [binary, {active, false}]),
  Req = "GET /admin/metadata?mount=/stream&mode=updinfo&song=before-upgrade HTTP/1.1\r\nAuthorization: Basic " ++ base64:encode_to_string("admin:hackme") ++ "\r\n\r\n",
  ok = gen_tcp:send(S, Req),
  {ok, _} = gen_tcp:recv(S, 0, 3000), halt().' >/dev/null 2>&1
for _ in $(seq 1 20); do [[ $(meta_count) -gt 0 ]] && break; sleep 0.5; done
[[ $(meta_count) -gt 0 ]] || { echo "No StreamTitle frames before the upgrade, so there is nothing to compare against."; cat "$tmp/stream.log" >&2; exit 1; }

count() { local c; c=$(cat "$tmp/count" 2>/dev/null) || c=; printf '%s' "${c:-0}"; }
sleep 1
before=$(count)
[[ $before -gt 0 ]] || { echo "Listener received nothing before the upgrade."; cat "$tmp/stream.log" >&2; exit 1; }

"${run[@]}" ./scripts/upgrade.sh 0.1.1
[[ $(query 'whereis(ice_sup).') == "$sup" ]] || { echo "ice_sup restarted by the relup."; exit 1; }
[[ $(query 'station_probe:revision().') == patched ]] || { echo "station_probe still baseline after the relup."; exit 1; }
[[ $(query 'lists:keymember("0.1.1", 2, release_handler:which_releases(permanent)).') == true ]] || { echo "0.1.1 is not the permanent release."; exit 1; }
mounted || { echo "Mount lost after the upgrade."; exit 1; }
sleep 1
after=$(count)
[[ $after -gt $before ]] || { echo "Listener got no audio across the upgrade ($before -> $after)."; cat "$tmp/stream.log" >&2; exit 1; }
kill -0 "$stream_pid" 2>/dev/null || { echo "Stream client died."; cat "$tmp/stream.log" >&2; exit 1; }

# ICY metadata is a second code path than the audio. A listener that asked
# for it must still be seeing StreamTitle frames after the relup.
meta_count() { local c; c=$(cat "$tmp/count.meta" 2>/dev/null) || c=; printf '%s' "${c:-0}"; }
meta_before=$(meta_count)
"${run[@]}" erl -noshell -eval '
  {ok, S} = gen_tcp:connect({127, 0, 0, 1}, '"$port"', [binary, {active, false}]),
  Req = "GET /admin/metadata?mount=/stream&mode=updinfo&song=after-upgrade HTTP/1.1\r\nAuthorization: Basic " ++ base64:encode_to_string("admin:hackme") ++ "\r\n\r\n",
  ok = gen_tcp:send(S, Req),
  {ok, _} = gen_tcp:recv(S, 0, 3000), halt().' >/dev/null 2>&1
for _ in $(seq 1 20); do [[ $(meta_count) -gt $meta_before ]] && break; sleep 0.5; done
meta_after=$(meta_count)
[[ $meta_after -gt $meta_before ]] || { echo "No new StreamTitle frame after the upgrade ($meta_before -> $meta_after)."; cat "$tmp/stream.log" >&2; exit 1; }

# The stats table holds {hidden_marker, ...} rows beside {source, ...} rows,
# and both must still read correctly: a patch that broke the table would
# lose every mount or every hidden flag without failing the audio.
[[ $(query 'is_list(ice_stats:all_sources()).') == true ]] || { echo "Stats unreadable after the upgrade."; exit 1; }
[[ $(query 'ice_stats:hidden(<<"/stream">>).') == false ]] || { echo "An unhidden mount reads as hidden after the upgrade."; exit 1; }
[[ $(query 'begin ok = ice_stats:hide(<<"/stream">>), H = ice_stats:hidden(<<"/stream">>), ok = ice_stats:unhide(<<"/stream">>), H end.') == true ]]     || { echo "The hidden marker cannot be written or read after the upgrade."; exit 1; }
echo "audio: $before -> $after bytes; metadata frames after the upgrade: $meta_after; stats table reads both row shapes"

# Exercise the actual downgrade instructions, then promote the same package
# again before continuing. Count bytes after rollback to exclude buffered reads.
"${run[@]}" "$bin" downgrade 0.1.0
[[ $(query 'station_probe:revision().') == baseline ]] || { echo "Baseline code was not restored."; exit 1; }
[[ $(query 'lists:keymember("0.1.0", 2, release_handler:which_releases(permanent)).') == true ]]
[[ $(query 'whereis(ice_sup).') == "$sup" ]]
mounted
rollback_start=$(count)
sleep 1
rollback_end=$(count)
[[ $rollback_end -gt $rollback_start ]] || { echo "Audio stopped after rollback."; exit 1; }
echo "Rollback restored 0.1.0 with audio ($rollback_start -> $rollback_end bytes)"
"${run[@]}" "$bin" install 0.1.1
[[ $(query 'station_probe:revision().') == patched ]]
[[ $(query 'lists:keymember("0.1.1", 2, release_handler:which_releases(permanent)).') == true ]]

# The patch tool refuses what a relup cannot do safely. Each refusal must
# leave no package behind, so a retry after fixing the cause still works.
refuses() { # <name> <expect-substring>
    if "${run[@]}" ./scripts/prepare-upgrade.sh 0.1.2 >/dev/null 2>"$tmp/refusal.log"; then
        echo "$1: prepare-upgrade.sh accepted an unsafe patch."; exit 1
    fi
    grep -q "$2" "$tmp/refusal.log" || { echo "$1: wrong reason:"; cat "$tmp/refusal.log" >&2; exit 1; }
    [[ ! -e _build/releases/station-0.1.2.tar.gz ]] || { echo "$1: refused patch was still published."; exit 1; }
}
cp apps/ice/src/station_probe.erl "$tmp/probe.erl"
cp apps/ice/src/ice.app.src "$tmp/ice.app.src"
# A module that disappears: the old code keeps running under a load_module-only relup.
rm apps/ice/src/station_probe.erl
refuses "removed module" "Module set changed"
cp "$tmp/probe.erl" apps/ice/src/station_probe.erl
# A .app env change: the app is not restarted, so the running node keeps the old env.
sed -i.bak 's/{env, \[$/{env, [{scan_ms, 1},/' apps/ice/src/ice.app.src && rm -f apps/ice/src/ice.app.src.bak
refuses "application metadata" "Application metadata changed"
cp "$tmp/ice.app.src" apps/ice/src/ice.app.src
# An OTP app version that differs between the base and the patch: the .rel
# carries those versions, and a patch cannot move the node onto another OTP.
# Repack the base with sasl bumped, as if the installed base came from
# another OTP. (The guards run before any node is touched.)
cp _build/releases/station-0.1.1.tar.gz "$tmp/base-0.1.1.tar.gz"
mkdir -p "$tmp/relfix" && tar -xzf "$tmp/base-0.1.1.tar.gz" -C "$tmp/relfix"
sed -i.bak 's/{sasl, *"\([0-9.]*\)"/{sasl,"\1.1"}/' "$tmp/relfix/releases/0.1.1/station.rel"
grep -qE '\{sasl, *"[0-9.]+\.1"\}' "$tmp/relfix/releases/0.1.1/station.rel" \
    || { echo "Could not bump the sasl version in the base .rel; refusing to run a vacuous check."; exit 1; }
# Repack with the same bare member names the patch archive uses, so the
# script's member-selecting extraction sees an identical layout.
( cd "$tmp/relfix" && tar -czf "$tmp/relfix.tar.gz" releases lib bin )
mv "$tmp/relfix.tar.gz" _build/releases/station-0.1.1.tar.gz
refuses "otp app version" "Application layout changed"
mv "$tmp/base-0.1.1.tar.gz" _build/releases/station-0.1.1.tar.gz
# A refused run publishes nothing, so the same version is still buildable once fixed.
"${run[@]}" ./scripts/prepare-upgrade.sh 0.1.2 >/dev/null || { echo "prepare-upgrade.sh 0.1.2 failed after a refusal was cleared:"; exit 1; }

# Once 0.1.1 is permanent, the 0.1.1 package no longer applies to this node.
if "${run[@]}" ./scripts/upgrade.sh 0.1.1 >/dev/null 2>"$tmp/refusal.log"; then
    echo "upgrade.sh re-applied an already-running version."; exit 1
fi
grep -q "permanent release 0.1.0" "$tmp/refusal.log" || { cat "$tmp/refusal.log" >&2; exit 1; }

# An interrupted staging copy leaves only the temp name behind; it must not
# block the retry, and the retry must go through while the stream is live.
head -c 1000 _build/releases/station-0.1.2.tar.gz > "$tmp/install/releases/station-0.1.2.tar.gz.tmp"
before2=$(count)
"${run[@]}" ./scripts/upgrade.sh 0.1.2 >/dev/null
[[ $(query 'application:get_key(ice, vsn) =:= {ok, "0.1.2"}.') == true ]] || { echo "0.1.2 did not go live: $(query 'application:get_key(ice, vsn).')"; exit 1; }
[[ $(query 'lists:keymember("0.1.2", 2, release_handler:which_releases(permanent)).') == true ]] || { echo "0.1.2 is not permanent."; exit 1; }
sleep 1
after2=$(count)
[[ $after2 -gt $before2 ]] || { echo "Listener got no audio across the second upgrade ($before2 -> $after2)."; exit 1; }
# The leftover from the interrupted attempt is harmless and is left alone;
# what must not exist is a temp file from this run's own staging.
[[ -e "$tmp/install/releases/station-0.1.2.tar.gz.tmp" ]] || { echo "The pre-existing .tmp vanished; the test no longer proves a retry past it."; exit 1; }
[[ -z $(ls "$tmp"/install/releases/station-0.1.2.tar.gz.tmp.* 2>/dev/null) ]] || { echo "This run left a staging temp behind."; exit 1; }

# An upgrade that installed but never became permanent leaves a `current`
# release that is not the permanent one. A patch built for the permanent
# version must then refuse, since the relup would not match what is running.
# Done last: it leaves the node in that state until it is restarted.
"${run[@]}" ./scripts/prepare-upgrade.sh 0.1.3 >/dev/null \
    || { echo "prepare-upgrade.sh 0.1.3 failed:"; exit 1; }
# The launcher's `install` makes the release permanent as well, so the state
# is reached the way a crash between install and make_permanent would leave
# it: the launcher unpacks (correct file naming), release_handler installs.
cp _build/releases/station-0.1.3.tar.gz "$tmp/install/releases/"
"${run[@]}" "$bin" unpack 0.1.3 >/dev/null 2>&1 || { echo "could not unpack 0.1.3."; exit 1; }
[[ $(query 'case release_handler:install_release("0.1.3") of {error, _} -> false; _ -> true end.') == true ]] \
    || { echo "could not install 0.1.3 without making it permanent."; exit 1; }
[[ $(query 'lists:keymember("0.1.3", 2, release_handler:which_releases(current)).') == true ]] || { echo "0.1.3 is not current; state not reached."; exit 1; }
# The 0.1.3 package was built from 0.1.2, which is still permanent, so only
# the current-release check stands between it and a wrong relup.
if "${run[@]}" ./scripts/upgrade.sh 0.1.3 >/dev/null 2>"$tmp/refusal.log"; then
    echo "upgrade.sh applied a patch over a non-permanent current release."; exit 1
fi
grep -q "running release is 0.1.3, not 0.1.2" "$tmp/refusal.log" || { cat "$tmp/refusal.log" >&2; exit 1; }

stop "$node"
start
[[ $(query 'application:get_key(ice, vsn) =:= {ok, "0.1.2"}.') == true ]] || { echo "0.1.2 is not the release that booted: $(query 'application:get_key(ice, vsn).')"; exit 1; }
echo "Upgrade test passed: 0.1.0 -> 0.1.1 -> 0.1.2 live and after restart; listener kept streaming ($before -> $after -> $after2 bytes); refusals pinned: removed module, .app metadata, OTP app version, already-permanent, non-permanent current"
