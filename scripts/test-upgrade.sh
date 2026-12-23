#!/usr/bin/env bash
# Live relup proof: build 0.1.0, boot it, patch to 0.1.1 while it streams.
set -euo pipefail
cd -P "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/station-upgrade.XXXXXXXX")
node= epmd= ffm=
stop() {
    [[ -n "$1" ]] || return 0
    kill "$1" 2>/dev/null || true
    wait "$1" 2>/dev/null || true
}
trap 'stop "$node"; stop "$epmd"; stop "$ffm"; rm -rf "$tmp"' EXIT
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
read -r epmd_port epmd_port2 <<< "$ports"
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
trap 'stop "$node"; stop "$epmd"; stop "$ffm"; stop "$stream_pid"; rm -rf "$tmp"' EXIT
# Mount names are binaries in the registry.
mounted() { [[ $(query 'is_pid(ice_mount_registry:whereis(<<"/stream">>)).') == true ]]; }
for _ in $(seq 1 40); do mounted && break; sleep 0.25; done
mounted || { echo "Source never mounted."; cat "$tmp/stream.log" >&2; exit 1; }

count() { cat "$tmp/count" 2>/dev/null || echo 0; }
sleep 1
before=$(count)
[[ $before -gt 0 ]] || { echo "Listener received nothing before the upgrade."; cat "$tmp/stream.log" >&2; exit 1; }

"${run[@]}" ./scripts/upgrade.sh 0.1.1
[[ $(query 'whereis(ice_sup).') == "$sup" ]]
[[ $(query 'station_probe:revision().') == patched ]]
[[ $(query 'lists:keymember("0.1.1", 2, release_handler:which_releases(permanent)).') == true ]]
mounted || { echo "Mount lost after the upgrade."; exit 1; }
sleep 1
after=$(count)
[[ $after -gt $before ]] || { echo "Listener got no audio across the upgrade ($before -> $after)."; cat "$tmp/stream.log" >&2; exit 1; }
kill -0 "$stream_pid" 2>/dev/null || { echo "Stream client died."; cat "$tmp/stream.log" >&2; exit 1; }

stop "$node"
start
[[ $(query 'station_probe:revision().') == patched ]]
echo "Upgrade test passed: 0.1.0 -> 0.1.1 (live relup and after restart; listener kept streaming: $before -> $after bytes)"
