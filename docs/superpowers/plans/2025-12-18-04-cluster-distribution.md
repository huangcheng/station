# Cluster distribution Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A source connected to one node is served, with correct stats and admin, on every node of an Erlang cluster, and the cluster is invisible on the Icecast wire.

**Architecture:** A new `ice_cluster` gen_server per node connects the configured peers and joins a `pg` scope so every node finds the others' `ice_cluster` pid with a local read. Mounts announce themselves to peers with two replicated messages into a second registry table; `whereis_mount/1` stays a lock-free ETS read. The mount's home node is the single writer of its stats: remote listeners send bumps to it as casts, and it publishes absolute values to peers. Listeners monitor the mount pid and follow their own node's fallback chain on `noproc` or `noconnection`.

**Tech Stack:** Erlang/OTP 27+, `kernel` only (`pg`, `net_kernel`, `erpc`, `peer`). No external deps.

**Spec:** `docs/superpowers/specs/2025-12-18-cluster-distribution-design.md`

## Global Constraints

- Spec on the wire: no new endpoint, header, status or stats tag. The only config addition is the station-only `<cluster>` element (Ruling).
- Every `gen_server` touched or added implements `code_change/3`.
- Location-transparent messages on the audio path; no `rpc` on the audio path or on mount lookup.
- Tests: two nodes in one VM via `peer:start/1`; never a real remote host; `radio.example.com` in examples.
- Every task ends with `rebar3 eunit` and `rebar3 xref` green; run the suite three times before committing.
- Four-space indent, `-spec` on every export, English user-visible strings.

## Review Focus

1. **A listener on node B for a mount whose home node A is lost mid-stream.** Expected: the listener moves to B's fallback chain or is closed cleanly, never left hanging. Task 4.
2. **A source reconnecting to a different node after its home node died.** Expected: every node's registry switches to the new pid and the old entry is gone. Task 2.
3. **`<cluster>` present but a peer is down at boot.** Expected: the node starts, serves locally, and connects when the peer comes up. Task 1.
4. **A remote listener whose node vanishes without unsubscribing.** Expected: the mount drops it and the listener count falls. Task 3.
5. **`/admin/listclients` for a remote mount.** Expected: rows for listeners on every node, with the listener's own ip and user agent. Task 5.

---

### Task 1: `<cluster>` config, `ice_cluster`, and the two-node test harness

**Files:**
- Modify: `src/ice_config.erl`, `src/ice_sup.erl`, `config/icecast.xml`, `test/ice_config_tests.erl`, `test/ice_test_helpers.erl`
- Create: `src/ice_cluster.erl`, `test/ice_cluster_tests.erl`

**Interfaces:**
- Produces: `ice_config:get(cluster) -> [string()]` — configured peer node names, `[]` when absent.
- Produces: `ice_cluster:start_link/0 -> {ok, pid()} | {error, term()}`; `ice_cluster:peers/0 -> [pid()]` — the `ice_cluster` pids of every connected peer, a local `pg` read, never including `self()`.
- Produces (harness): `ice_test_helpers:write_peer_config/0 :: () -> file:filename()`; `code_path/0 :: () -> string()`; `start_app_on/1 :: (node()) -> {ok, [atom()]}`; `peer_port/0 :: () -> inet:port_number()`; `peer_connect/0 :: () -> {ok, gen_tcp:socket()}`; `peer_listen/1 :: (binary()) -> {ok, gen_tcp:socket()} | {error, term()}`; `peer_request/2 :: (string(), [{string(), string()}]) -> {ok, binary()} | {error, term()}`; `with_peer_config/2 :: ([{atom(), string() | [{atom(), string()}]}], fun(() -> term())) -> term()`.

- [ ] **Step 1: Write the failing config test** in `test/ice_config_tests.erl`:

```erlang
cluster_config_test() ->
    Path = ice_test_helpers:write_config([{cluster, [{node, "b.radio.example.com"}, {node, "c.radio.example.com"}]}]),
    {ok, _} = ice_config:load(Path),
    ?assertEqual(["b.radio.example.com", "c.radio.example.com"], ice_config:get(cluster)).

no_cluster_config_test() ->
    Path = ice_test_helpers:write_config([]),
    {ok, _} = ice_config:load(Path),
    ?assertEqual([], ice_config:get(cluster)).
```

- [ ] **Step 2: Run** `rebar3 eunit --module=ice_config_tests` — FAIL with `unknown_config_key cluster`.

- [ ] **Step 3: Implement the config element.** `src/ice_config.erl`: a `cluster = [] :: [string()]` record field (after `aliases`); a `fold_root/2` clause for `#xmlElement{name = cluster, content = C}` that collects `text(Content')` of each `node` child; `record_index(cluster)`; the default is `[]` through the record default.

- [ ] **Step 4: Write the cluster test module skeleton** in `test/ice_cluster_tests.erl`. One peer serves the whole module: a boot costs 5 to 13 s. The origin becomes a distributed node in `setup` and stops being one in `cleanup`.

```erlang
-module(ice_cluster_tests).
-include_lib("eunit/include/eunit.hrl").
-define(ORIGIN, 'station_test@localhost').
-define(PEER, "station_peer").

cluster_test_() ->
    {setup, fun start/0, fun stop/1,
     {inorder, [{"source on origin heard on peer", fun source_on_origin_heard_on_peer/0},
                {"stats agree across nodes", fun stats_agree_across_nodes/0},
                {"killsource on peer drops origin source", fun killsource_on_peer_drops_origin_source/0},
                {"fallback on peer catches origin mount", fun fallback_on_peer_catches_origin_mount/0},
                {"moveclients across nodes", fun moveclients_across_nodes/0},
                {"same mount on two nodes refused", fun same_mount_on_two_nodes_refused/0},
                {"fallback when home node is lost", fun fallback_when_home_node_is_lost/0}]}}.

start() ->
    {ok, _} = net_kernel:start(?ORIGIN, #{name_domain => shortnames}),
    Config = ice_test_helpers:write_peer_config(),
    {ok, Peer, Node} = peer:start(#{name => ?PEER, host => "localhost",
                                   args => ["-pa", ice_test_helpers:code_path(), "-env", "ICE_CONFIG", Config]}),
    {ok, _} = ice_test_helpers:start_app_on(Node),
    #{peer => Peer, node => Node, config => Config}.

stop(#{peer := Peer}) ->
    peer:stop(Peer),
    net_kernel:stop().
```

- [ ] **Step 5: Run** `rebar3 eunit --module=ice_cluster_tests` — FAIL with `undefined function ice_test_helpers:write_peer_config/0`.

- [ ] **Step 6: Implement the harness** in `test/ice_test_helpers.erl`:

- `write_peer_config/0` — `render(Overrides, LogDir, Web, Admin)` with a fresh `tmp_root()` for `LogDir`/`Web`/`Admin`, plus `<cluster><node>station_test@localhost</node></cluster>`. It must also return the root so `stop/1` can delete it: return `{Path, Root}` and have `start/0` keep both.
- `code_path/0` — `filename:join(code:lib_dir(ice), "ebin")`.
- `start_app_on/1` — `erpc:call(Node, application, ensure_all_started, [ice])`.
- `peer_port/0` — `erpc:call(peer_node(), ice_listener, port, [])`, where `peer_node/0` is `list_to_atom("station_peer@localhost")`.
- `peer_connect/0`, `peer_listen/1`, `peer_request/2` — the existing `connect/0`, `listen/1`, `request/2` against `peer_port/0`.
- `with_peer_config/2` — `with_station(Overrides, Fun)` with `Overrides` carrying `{cluster, [{node, "station_peer@localhost"}]}` prepended, so the origin's station knows the peer.

- [ ] **Step 7: Run** `rebar3 eunit --module=ice_cluster_tests` — the fixture boots the peer and the first test fails on `ice_test_helpers:send_audio/2` being undefined (that helper is Task 2's). Add `send_audio/2 :: (binary(), binary()) -> ok` now: `gen_tcp:send(S, Bytes)` where `S` is the source socket the helper recorded for the mount. Record source sockets in the process dictionary under `{ice_source, Mount}` from `source/2`.

- [ ] **Step 8: Implement `ice_cluster`** in `src/ice_cluster.erl`, a `gen_server` registered `{local, ice_cluster}`:

- `init/1`: `pg:start_link(ice_cluster)` (the scope is linked to this process and dies with it), `pg:join(ice_cluster, nodes, self())`, `net_kernel:monitor_nodes(true)`, `self() ! connect`.
- `handle_info(connect, S)`: for each `ice_config:get(cluster)` name not in `[node() | nodes()]`, `net_kernel:connect_node/1`; names still missing get `erlang:send_after(?RETRY_MS, self(), {retry, Name})`.
- `handle_info({nodeup, Node, _}, S)`: log at info, reply with nothing.
- `handle_info({nodedown, Node, _}, S)`: log at info, `erlang:send_after(?RETRY_MS, self(), {retry, list_to_atom(atom_to_list(Node))})` when the node is configured.
- `peers/0` — `pg:get_members(ice_cluster, nodes) -- [self()]`.
- `-define(RETRY_MS, 5000).` Implement `code_change/3`.

- [ ] **Step 9: Wire into `ice_sup`** after `ice_mount_registry` and before `ice_relay_sup`. `config/icecast.xml` gains a commented `<cluster>` example with `radio.example.com` names.

- [ ] **Step 10: Run** `rebar3 eunit --module=ice_cluster_tests` and `--module=ice_config_tests` — the config tests PASS; the cluster fixture boots; the cluster tests still fail on Tasks 2 to 5. `rebar3 xref` — PASS.

Spec goal 5, a node without `<cluster>` behaves exactly as before, is proven two ways: `no_cluster_config_test` pins `[]`, and the existing 98 tests run unchanged against a station whose config has no `<cluster>` block (so `ice_cluster` starts, joins an empty `pg` scope, connects to nothing, and is never on any path). Any change to an existing test to make it pass after Task 1 is a regression of that goal, not a test to update.

- [ ] **Step 11: Commit** `Add the cluster config element and ice_cluster`

### Task 2: Replicated mount registry

**Files:**
- Modify: `src/ice_mount_registry.erl`, `src/ice_mount.erl`
- Test: `test/ice_cluster_tests.erl`

**Interfaces:**
- Consumes: `ice_cluster:peers/0 -> [pid()]` (Task 1).
- Produces: `ice_mount_registry:announce/2 :: (binary(), #{binary() => binary()}) -> ok` — called by the mount after its local registration; sends `{mount_up, Name, Self, Props}` to every peer's `ice_cluster` pid.
- Produces: `ice_mount_registry:retract/1 :: (binary()) -> ok` — called by the mount in `terminate`; sends `{mount_down, Name}` to every peer's `ice_cluster` pid.
- Produces: `ice_cluster:mounts/0 :: () -> [{binary(), pid()}]` — every mount this node knows about, local and remote; used by the `nodeup` exchange.
- Produces: `ice_stats:get_source/1 :: (binary()) -> #{binary() => binary()} | undefined` — a direct ETS read of a mount's props row; used by `announce`, the `nodeup` exchange and Task 3's `publish`.
- Changes: `ice_mount_registry:whereis/1` returns a remote pid for a mount whose home is elsewhere.

- [ ] **Step 1: Write the failing test**

```erlang
source_on_origin_heard_on_peer() ->
    ice_test_helpers:with_peer_config([{'source-password', "pw"}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{<<"name">> => <<"Cluster Show">>}),
        {ok, L} = ice_test_helpers:peer_listen(<<"/live">>),
        {ok, Head} = gen_tcp:recv(L, 0, 5000),
        ?assertNotEqual(nomatch, binary:match(Head, <<"icy-name: Cluster Show">>)),
        ok = ice_test_helpers:send_audio(<<"/live">>, <<"CLUSTER">>),
        ?assertEqual({ok, <<"CLUSTER">>}, gen_tcp:recv(L, 7, 5000))
    end).

same_mount_on_two_nodes_refused() ->
    ice_test_helpers:with_peer_config([{'source-password', "pw"}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        ?assertMatch({error, {source_rejected, <<"HTTP/1.0 403", _/binary>>}},
                     ice_test_helpers:peer_source(<<"/live">>, #{}))
    end).
```

Add `peer_source/2` to the harness, the existing `source/2` against `peer_port/0`.

- [ ] **Step 2: Run** — FAIL (`econnrefused` or `404`: the peer has no `/live`).

- [ ] **Step 3: Implement the replicated registry.** `src/ice_mount_registry.erl`:

- A second public ETS table `ice_mounts_remote` (`set`, `{read_concurrency, true}`, heir `ice_sup`), created in `init/1` beside `ice_mounts`, holding `{Name, Pid}`.
- `whereis/1`: local lookup first, then the remote table.
- The registry process receives `{mount_up, Name, Pid, Props}` from peers' `ice_cluster` (which forwards to it, see Step 5): insert `{Name, Pid}`, `erlang:monitor(process, Pid)`, and apply `Props` with `ice_stats:source_remote/2`. On `{mount_down, Name}`: delete. On `'DOWN'` for a remote pid: delete that entry and call `ice_stats:source_remote_down/1` with its name (keep `{Ref, Name}` in the state map).
- `announce/2`: `lists:foreach(fun(P) -> P ! {mount_up, Name, self(), Props} end, ice_cluster:peers())`, called from the mount process so `self()` is the mount.
- `retract/1`: same with `{mount_down, Name}`.
- `mounts/0` lives in `ice_cluster`: `[{N, P} || {N, P} <- ets:tab2list(ice_mounts)] ++ ets:tab2list(ice_mounts_remote)`.

- [ ] **Step 4: Announce and retract from the mount.** In `ice_mount:attach/4`, after `ice_mount_registry:register` returns `{ok, _}`, call `ice_mount_registry:announce(Mount, SourcePropsOfTheMount)`. The mount's effective props (after `apply_mount_overrides`) are computed in `init/1`; so instead, announce from `init/1` right after `ice_stats:source_up/3` with `Props`, which keeps the home node as the publisher of the props the cluster will see. In `terminate/2`, call `ice_mount_registry:retract(M)` before `ice_stats:source_down(M)`.

- [ ] **Step 5: Route peer announcements through `ice_cluster`.** A peer sends `{mount_up, ...}` to this node's `ice_cluster` pid (found by `pg`); `ice_cluster:handle_info({mount_up, _, _, _} = Msg, S)` forwards it with `gen_server:cast(ice_mount_registry, Msg)`, same for `mount_down`. This keeps the registry's pid local-only and makes `ice_cluster` the one address a peer needs.

- [ ] **Step 6: `attach/4` refuses a name that is live anywhere.** With `whereis_mount/1` now returning remote pids, the existing `gen_server:call(Existing, is_file_source)` would be a distributed call. Guard it: only call `is_file_source` when `node(Existing) =:= node()`; a remote existing pid is `{error, mount_in_use}` outright.

- [ ] **Step 7: Late joiners.** In `ice_cluster:handle_info({nodeup, Node, _}, S)`, after logging, send this node's mount list to the new peer: `[{mount_up, N, P, Props} || {N, P} <- ice_cluster:mounts(), node(P) =:= node()]`, with `Props` from `ice_stats:get_source/1` (add `-spec get_source(binary()) -> #{binary() => binary()} | undefined`, a direct ETS read). The new peer's `ice_cluster` applies them as if the mounts had just announced themselves.

- [ ] **Step 8: Run** — the two tests PASS. `rebar3 xref` — PASS.

- [ ] **Step 9: Commit** `Replicate the mount registry across nodes`

### Task 3: Cross-node stats and remote listeners

**Files:**
- Modify: `src/ice_stats.erl`, `src/ice_mount.erl`, `src/ice_listen_conn.erl`, `src/ice_mount_registry.erl`
- Test: `test/ice_cluster_tests.erl`

**Interfaces:**
- Consumes: `ice_mount_registry:whereis/1` (Task 2).
- Produces: `ice_stats:source_remote/2 :: (binary(), #{binary() => binary()}) -> ok` and `ice_stats:source_remote_down/1 :: (binary()) -> ok` — a peer applies a mount's props without owning its counters.
- Produces: `ice_stats:remote_bump/3 :: (binary(), atom(), integer()) -> ok` — a listener on another node casts `{stats_bump, Mount, Key, N}` to the mount pid; the mount applies it locally and publishes.
- Produces: `ice_mount:publish/1 :: (binary()) -> ok` — the mount sends `{stats_publish, Mount, Counters, Props}` to each peer's `ice_cluster`; peers' `ice_stats` apply the absolute values.
- Changes: `listener_connections` is bumped once per connection (fixes the double count in `ice_web:route/5` and `ice_mount`'s subscribe).

- [ ] **Step 1: Write the failing test**

```erlang
stats_agree_across_nodes() ->
    ice_test_helpers:with_peer_config([{'source-password', "pw"}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{<<"name">> => <<"Stats">>}),
        {ok, _} = ice_test_helpers:peer_listen(<<"/live">>),
        ?assertEqual(ok, ice_test_helpers:await(fun() -> xml_tag(peer_request("/admin/stats", [basic("admin","hackme")]), <<"listeners">>) end, <<"1">>, 100)),
        ?assertEqual(<<"/live">>, xml_tag(request("/admin/stats", [basic("admin","hackme")]), <<"mount">>)),
        ?assertEqual(xml_tag(peer_request("/status-json.xsl", []), <<"listeners">>),
                     xml_tag(request("/status-json.xsl", []), <<"listeners">>))
    end).
```

Add `xml_tag/2 :: ({ok, binary()} | {error, term()}, binary()) -> binary() | undefined` to the harness: the first `<Tag>` element's text in the body (for JSON, the first `"listeners":` value). The `await/3` helper polls 20 ms apart.

- [ ] **Step 2: Run** — FAIL (the peer's `/admin/stats` shows no listener, or no mount).

- [ ] **Step 3: Implement remote props and the owner's publish.** `src/ice_stats.erl`:

- `source_remote/2`: insert `{source, Mount, Props}` and zero the per-mount counters if absent; bump `source_total_connections` and `source_relay_connections` or `source_client_connections` **not at all** (a peer does not count a remote source's connection; `sources` in `icestats` is derived from the `{source, _, _}` rows, so it is right automatically).
- `source_remote_down/1`: delete the source row and its counters.
- `handle_call({publish_apply, Mount, Counters, Props}, ...)`: `ets:insert` of `{source, Mount, Props}` and `{counter, {K, Mount}, V}` for each `Counters` entry, plain inserts, no bumps.
- `handle_call({stats_bump, Mount, Key, N}, ...)`: the same as `bump({Key, Mount}, N)` but accepted as a cast-free message; implemented by routing through `bump/2` inside the mount (see Step 4), so no new `handle_call` is needed.

- [ ] **Step 4: The mount owns and publishes.** `src/ice_mount.erl`:

- `handle_cast({stats_bump, Key, N}, State)`: `ok = ice_stats:bump({Key, State#state.mount}, N)`, then `publish(State)`.
- `publish/1`: read the mount's counters from `ice_stats` (`listeners`, `listener_peak`, `slow_listeners`, `bytes_read`, `bytes_sent`, `stream_start`) and props with `ice_stats:get_source/1`; send `{stats_publish, Mount, Counters, Props}` to each `ice_cluster:peers()`.
- Call `publish` after every local stats change: in `subscribe` (after the bumps), `drop/2` (after the bumps), and `{audio, Bytes}` (after `bytes_read`), `{title, Title}` (after `source_set`), and on `handle_cast({title, ...})`'s `source_set`. Publishing on every audio chunk is one message per chunk per peer; acceptable for a LAN cluster at Icecast chunk sizes, and the alternative (a periodic flush) delays the numbers the spec wants equal. Keep it per chunk.
- `ice_stats:remote_bump/3`: `whereis_mount(Mount) ! {stats_bump, Mount, Key, N}` when `node(Pid) =/= node()`, else `ice_stats:bump({Key, Mount}, N)`.

- [ ] **Step 5: Route the publishes.** `ice_cluster:handle_info({stats_publish, Mount, Counters, Props}, S)` forwards to `ice_stats` with `gen_server:call(ice_stats, {publish_apply, ...})`. `ice_cluster:handle_info({mount_up, ...})` (Task 2) also triggers `publish` of that mount's stats on the home node when the peer comes up, so the late joiner gets numbers too.

- [ ] **Step 6: The listener reports to the owner.** In `src/ice_listen_conn.erl`, replace the three `ice_stats:bump({bytes_sent, Mount}, N)` / `bump({slow_listeners, Mount})` calls with `ice_stats:remote_bump(Mount, bytes_sent, N)` and `remote_bump(Mount, slow_listeners, 1)`; `remote_bump` is a local bump when the mount is local, so the single-node path is unchanged.

- [ ] **Step 7: Fix the double `listener_connections`.** Remove the `ice_stats:bump(listener_connections)` from `ice_mount`'s subscribe handler (`ice_mount.erl:248`); the listener's node counts the connection where it happened (`ice_web:route/5` and `ice_listen_conn`'s full branch keep theirs). Record the Ruling in the ledger.

- [ ] **Step 8: Run** — PASS. Full `rebar3 eunit` (the existing `ice_stats_tests` and `ice_web_tests` must still pass; a test that asserted the doubled value would fail here, and none does). `rebar3 xref` — PASS.

- [ ] **Step 9: Commit** `Own a mount's stats on its home node and publish to peers`

### Task 4: Fallback across nodes and the home node's loss

**Files:**
- Modify: `src/ice_listen_conn.erl`, `src/ice_fallback.erl`
- Test: `test/ice_cluster_tests.erl`

**Interfaces:**
- Consumes: `whereis_mount/1` cluster-wide (Task 2); `ice_stats:remote_bump/3` (Task 3).
- Consumes (harness): `send_peer_audio/2 :: (binary(), binary()) -> ok` — `send_audio/2` against the peer's source socket; `peer_node/0 :: () -> node()`.
- Produces: `ice_listen_conn` monitors the mount pid; a `'DOWN'` with `noproc` or `noconnection` is handled like `{mount_fallback, Mount, Dest}` with `Dest` resolved on the listener's node.

The peer's config carries the fallback for the whole module: `write_peer_config/0` always includes `<mount><mount-name>/live</mount-name><fallback-mount>/fb</fallback-mount></mount>`. A `/fb` fallback on the peer costs the other tests nothing (it only resolves when `/live` is gone there), so the peer's application is never restarted between tests.

- [ ] **Step 1: Write the failing tests**

```erlang
fallback_on_peer_catches_origin_mount() ->
    ice_test_helpers:with_peer_config([{'source-password', "pw"}], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, _} = ice_test_helpers:peer_source(<<"/fb">>, #{}),
        {ok, L} = ice_test_helpers:peer_listen(<<"/live">>),
        {ok, _} = gen_tcp:recv(L, 0, 5000),
        gen_tcp:close(S),
        ok = ice_test_helpers:send_peer_audio(<<"/fb">>, <<"PEERFB">>),
        ?assertEqual({ok, <<"PEERFB">>}, gen_tcp:recv(L, 6, 5000))
    end).

fallback_when_home_node_is_lost() ->
    ice_test_helpers:with_peer_config([{'source-password', "pw"}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, _} = ice_test_helpers:peer_source(<<"/fb">>, #{}),
        {ok, L} = ice_test_helpers:peer_listen(<<"/live">>),
        {ok, _} = gen_tcp:recv(L, 0, 5000),
        ok = erpc:call(ice_test_helpers:peer_node(), erlang, disconnect_node, [node()]),
        ok = ice_test_helpers:send_peer_audio(<<"/fb">>, <<"PEERFB">>),
        ?assertEqual({ok, <<"PEERFB">>}, gen_tcp:recv(L, 6, 8000)),
        ice_test_helpers:await(fun() -> lists:member(ice_test_helpers:peer_node(), nodes()) end, true, 400)
    end).
```

The second test loses the origin as the peer sees it: `disconnect_node/1` on the peer side leaves the peer's control connection (which `peer:stop/1` uses) intact. After the assertion the test waits for `ice_cluster`'s reconnect to bring the nodes back together for the next test.

- [ ] **Step 2: Run** — FAIL (the listener hangs, or is closed with `404`).

- [ ] **Step 3: Implement the mount monitor in the listener.** `src/ice_listen_conn.erl`:

- `#client{}` gains `mount_ref :: reference() | undefined`.
- After each successful `subscribe` (`start_stream`, `move_to`, the `{move, Dest}` branch), `erlang:monitor(process, MountPid)` and store the ref; `demonitor` the previous one.
- New clause in `loop/4`: `{'DOWN', MRef, process, _Pid, Reason}` when `MRef =:= State#client.mount_ref` and `Reason =:= noproc orelse Reason =:= noconnection` — resolve `ice_fallback:resolve(Mount)` on this node; `{mount, Dest}` moves with `move_to(Socket, Mount, Dest, State, State#client.headers)`; otherwise `finish(Mount, State)`.
- `demonitor(MountRef, [flush])` in `finish/3`.
- A normal source disconnect already sends `{mount_fallback, Mount, Dest}` *before* the mount exits; the `DOWN` clause is the fallback path for the case where that message cannot arrive.

- [ ] **Step 4: The fallback chain on the listener's node.** `ice_fallback:resolve/1` already uses `ice_mount:whereis_mount/1`, which is cluster-wide after Task 2, so `/fb` on another node resolves. Verify `ice_fallback:target/1`'s process-dictionary guard (`get(ice_mount_self)`) does not fire in the listener (it does not: it is set only in the mount process). No change expected; add no code.

- [ ] **Step 5: Run** — PASS. Full `rebar3 eunit` and `rebar3 xref` — PASS.

- [ ] **Step 6: Commit** `Follow the fallback chain when a remote mount's node is lost`

### Task 5: Admin across nodes, `listclients`, and the docs

**Files:**
- Modify: `src/ice_admin.erl`, `src/ice_mount.erl`, `src/ice_cluster.erl`, `README.md`
- Test: `test/ice_cluster_tests.erl`

**Interfaces:**
- Consumes: everything above.
- Produces: `/admin/listclients` for a remote mount lists every node's listeners.
- Changes: `ice_mount:subscribe/5 :: (binary(), pid(), binary(), binary(), binary()) -> {ok, Id :: pos_integer(), Burst :: binary(), Props :: map()} | {error, full | no_mount}` — the three extra arguments are `Peer`, `Agent` and the listener's `node()`; `subscribe/2` stays as the local form. `ice_mount:listeners/1` returns `[{Id :: pos_integer(), Peer :: binary(), Agent :: binary(), Secs :: non_neg_integer()}]`. Its only caller is `ice_admin:listclients/1`; `ice_listen_conn` is the only caller of `subscribe`.

- [ ] **Step 1: Write the failing tests**

```erlang
killsource_on_peer_drops_origin_source() ->
    ice_test_helpers:with_peer_config([{'source-password', "pw"}], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, _} = ice_test_helpers:peer_request("/admin/killsource?mount=/live", [basic("admin", "hackme")]),
        ?assertEqual({error, closed}, gen_tcp:recv(S, 0, 5000))
    end).

moveclients_across_nodes() ->
    ice_test_helpers:with_peer_config([{'source-password', "pw"}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, _} = ice_test_helpers:peer_source(<<"/dst">>, #{}),
        {ok, L} = ice_test_helpers:peer_listen(<<"/live">>),
        {ok, _} = gen_tcp:recv(L, 0, 5000),
        {ok, _} = ice_test_helpers:request("/admin/moveclients?mount=/live&destination=/dst", [basic("admin", "hackme")]),
        ok = ice_test_helpers:send_peer_audio(<<"/dst">>, <<"MOVED">>),
        ?assertEqual({ok, <<"MOVED">>}, gen_tcp:recv(L, 5, 5000))
    end).

listclients_across_nodes() ->
    ice_test_helpers:with_peer_config([{'source-password', "pw"}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, _} = ice_test_helpers:peer_listen(<<"/live">>),
        ?assertEqual(ok, ice_test_helpers:await(fun() -> binary:match(request("/admin/listclients?mount=/live", [basic("admin", "hackme")]), <<"<Listeners>1</Listeners>") end, ok, 100))
    end).
```

`killclient` across nodes is covered by the same mechanism (the mount signals the subscriber pid, wherever it is); pin it in `listclients_across_nodes` by following with `/admin/killclient?mount=/live&id=1` on the origin and asserting the peer's listener socket closes.

- [ ] **Step 2: Run** — FAIL.

- [ ] **Step 3: Implement.** `ice_admin:route/4` for `killsource`, `moveclients`, `metadata`, `fallbacks`, `killclient` already calls `ice_mount:*` which resolves through `whereis_mount/1`; with a remote pid, `gen_server:call` is distributed and nothing changes. `ice_mount:listeners/1` returns `[{Id, Pid, Secs}]`; `ice_admin:listclients/1` renders `<IP>127.0.0.1</IP><UserAgent>Unknown</UserAgent>` for every row today. Change the mount to record each subscriber's ip and user agent at subscribe time: `subscribe/2` becomes `subscribe/5 :: (binary(), pid(), binary(), binary(), binary()) -> ...` taking `Peer`, `Agent` and the node; the mount stores `{Id, Ref, Since, Peer, Agent}` and `listeners/1` returns `[{Id, Peer, Agent, Secs}]`. `ice_admin:listclients/1` renders the real ip and agent (IP as `inet:ntoa` of the peer, user agent as sent). This is a spec fix independent of clustering: the docs' `listclients` shows each listener's own ip.

- [ ] **Step 4: Run** — PASS. Full `rebar3 eunit` and `rebar3 xref` — PASS, three times.

- [ ] **Step 5: README.** A "Cluster" section: `<cluster>` with `<node>` per peer, each node lists its peers, the Erlang node must be named and reachable (`-name`/`-sname` and `vm.args`'s `inet_dist_use_interface` must allow the peers' addresses), what is shared (mounts, stats) and what is per-node (`hostname`, `<mount>` blocks, logs, YP listing by the home node). State that `<cluster>` is station-only.

- [ ] **Step 6: Commit** `Serve admin across nodes and document the cluster`

### Task 6: Final review

- [ ] **Step 1: Self-review the branch** against the spec's Goals list, point by point; record gaps as `Ruling:` or `deferred` lines in `.superpowers/sdd/2025-12-18-04-cluster-distribution/progress.md`.
- [ ] **Step 2: Run `rebar3 as prod release`** — it builds; `vm.args` is unchanged.
- [ ] **Step 3: Record the ledger's final lines** and commit any doc change with `Record the cluster plan's rulings`.
