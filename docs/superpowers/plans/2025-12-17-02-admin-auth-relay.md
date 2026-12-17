# Plan 2 of 3: Admin, authentication, relay, fallback

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The `/admin/*` API with its auth rules, listener and source authentication (htpasswd and URL), pull relaying, and the full fallback behaviour.

**Architecture:** `ice_admin` is a module of request handlers dispatched from `ice_client`; every function returns raw XML, and the `.xsl` form renders HTML (Plan 3). Auth is a behaviour with two implementations behind one `ice_auth:check/4`. Relays are `gen_server`s that act as listeners on a remote server and `SOURCE` into a local mount. Fallback is owned by the mount: it resolves a chain and hands listener pids over.

**Tech Stack:** Erlang/OTP 27+, `crypto`, `inets`. No external deps.

**Spec:** `docs/design.md`. Depends on Plan 1.

## Global Constraints

As Plan 1.

## Review Focus

1. **Admin request with the mount's own credentials.** Accepted for mount-specific functions, rejected for `/admin/stats`. Task 1.
2. **`moveclients` to a mount with no source.** Rejected; listeners stay put. Task 1.
3. **Auth server is down.** Listener rejected; the failure is logged, not crashed. Task 2.
4. **Relay master unreachable at boot.** Server starts; relay retries every `master-update-interval`. Task 3.
5. **Fallback mount that itself falls back, when the root returns with `fallback-override`.** Listeners come all the way back to the root. Task 4.

---

### Task 1: Admin API

**Files:**
- Create: `src/ice_admin.erl`
- Modify: `src/ice_client.erl` (route `/admin/*`)
- Test: `test/ice_admin_tests.erl`

**Interfaces:**
- Consumes: `ice_stats:icestats/0`, `ice_mount:*`, `ice_http:*`.
- Produces: `ice_admin:handle/4` — `(Socket, Method, Function :: binary(), Query :: [{binary(), binary()}], Headers) -> ok`.
- Produces: `ice_admin:check_admin/2` — `(Headers, Scope :: general | {mount, Mount}) -> ok | {error, unauthorized}`.
- Produces: `ice_admin:xml/2` — `(Tag :: binary(), Children :: iodata) -> iodata`.

Functions and status codes, all with `WWW-Authenticate: Basic realm="Icecast2"` on failure:

| Path | Query | Result |
|---|---|---|
| `/admin/stats` | — | `<icestats>` |
| `/admin/listmounts` | — | `<icemounts>` |
| `/admin/listclients` | `mount` | `<icemount><listeners>` |
| `/admin/moveclients` | `mount`, `destination` | 200 or 400 |
| `/admin/killclient` | `mount`, `id` | 200 or 400 |
| `/admin/killsource` | `mount` | 200 or 404 |
| `/admin/fallbacks` | `mount`, `fallback` | 200 |
| `/admin/metadata` | `mount`, `mode=updinfo`, `song`, `url`, `charset` | 200 |

- [ ] **Step 1: Failing test**

```erlang
stats_requires_admin_test() ->
    ice_test_helpers:with_station([{'admin-password', "secret"}], fun() ->
        ?assertMatch({ok, <<"HTTP/1.0 401", _/binary>>},
                     ice_test_helpers:get("/admin/stats", [])),
        ?assertMatch({ok, <<"HTTP/1.0 200", _/binary>>},
                     ice_test_helpers:get("/admin/stats", [{"Authorization", basic("admin", "secret")}])),
        ?assertMatch({ok, <<"HTTP/1.0 401", _/binary>>},
                     ice_test_helpers:get("/admin/stats", [{"Authorization", basic("admin", "wrong")}]))
    end).

mount_creds_test() ->
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, [{'mount-name', "/live"}, {password, "mpw"}]}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        ?assertMatch({ok, <<"HTTP/1.0 200", _/binary>>},
                     ice_test_helpers:get("/admin/metadata?mount=/live&mode=updinfo&song=New",
                                          [{"Authorization", basic("source", "mpw")}])),
        ?assertMatch({ok, <<"HTTP/1.0 401", _/binary>>},
                     ice_test_helpers:get("/admin/stats", [{"Authorization", basic("source", "mpw")}])),
        ?assertEqual(<<"New">>, ice_stats:get({source, <<"/live">>}, <<"title">>))
    end).

kill_and_move_test() ->
    ice_test_helpers:with_station([{'source-password', "pw"}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/a">>, #{}),
        {ok, _} = ice_test_helpers:source(<<"/b">>, #{}),
        {ok, L} = ice_test_helpers:listen(<<"/a">>),
        Admin = [{"Authorization", basic("admin", "hackme")}],
        ?assertMatch({ok, <<"HTTP/1.0 200", _/binary>>},
                     ice_test_helpers:get("/admin/moveclients?mount=/a&destination=/b", Admin)),
        ?assertEqual([<<"/b">>], ice_test_helpers:listener_mounts(L)),
        ?assertMatch({ok, <<"HTTP/1.0 400", _/binary>>},
                     ice_test_helpers:get("/admin/moveclients?mount=/b&destination=/none", Admin)),
        ?assertMatch({ok, <<"HTTP/1.0 200", _/binary>>},
                     ice_test_helpers:get("/admin/killsource?mount=/b", Admin)),
        ?assertEqual(undefined, ice_stats:get({source, <<"/b">>}))
    end).
```

- [ ] **Step 2: Run** — FAIL.
- [ ] **Step 3: Implement.** `check_admin`: general scope requires `admin-user`/`admin-password`; mount scope accepts those or the mount's `username`/`password`. `killclient` looks up the listener id in `ice_mount:listeners/1` and sends it `{kick, Mount}`. `moveclients` requires the destination to be live; sends each listener `{move, DestMount}`.
- [ ] **Step 4: Run** — PASS. xref — PASS.
- [ ] **Step 5: Commit** `Implement the /admin API`.

### Task 2: Authentication

**Files:**
- Create: `src/ice_auth.erl`, `src/ice_auth_url.erl`
- Modify: `src/ice_config.erl` (`<authentication type=...><option name= value=>`), `src/ice_listen_conn.erl`, `src/ice_source.erl`
- Test: `test/ice_auth_tests.erl`

**Interfaces:**
- Produces: `ice_auth:listener/5` — `(Mount, Props, Headers, ClientId, Ip) -> {ok, #{timelimit => non_neg_integer() | undefined}} | {error, rejected}`.
- Produces: `ice_auth:listener_remove/5` — `(Mount, Headers, ClientId, Ip, DurationSec)` -> ok.
- Produces: `ice_auth:source/4` — `(Mount, User, Pass, Admin :: boolean()) -> ok | {error, rejected}`.
- Produces: `ice_auth:mount_add/1`, `mount_remove/1` — `(Mount) -> ok`.
- Produces: `ice_auth:htpasswd_add/3`, `htpasswd_del/2`, `htpasswd_list/1`.

- [ ] **Step 1: Failing test**

```erlang
htpasswd_test() ->
    File = filename:join(ice_test_helpers:tmpdir(), "htpasswd"),
    Mount = [{'mount-name', "/live"}, {authentication, [{type, "htpasswd"}, {option, [{name, "filename"}, {value, File}]}]}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, Mount}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        ok = ice_auth:htpasswd_add(<<"/live">>, "alice", "s3cret"),
        ?assertMatch({ok, <<"HTTP/1.0 200", _/binary>>},
                     ice_test_helpers:get("/live", [{"Authorization", basic("alice", "s3cret")}])),
        ?assertMatch({ok, <<"HTTP/1.0 401", _/binary>>},
                     ice_test_helpers:get("/live", [{"Authorization", basic("alice", "wrong")}])),
        ?assertMatch({ok, <<"HTTP/1.0 401", _/binary>>}, ice_test_helpers:get("/live", []))
    end).

url_auth_test() ->
    Auth = ice_test_helpers:auth_server(#{"icecast-auth-user" => "1", "icecast-auth-timelimit" => "60"}),
    Opts = [{option, [{name, "listener_add"}, {value, Auth}]},
            {option, [{name, "listener_remove"}, {value, Auth}]},
            {option, [{name, "timelimit_header"}, {value, "icecast-auth-timelimit:"}]}],
    Mount = [{'mount-name', "/live"}, {authentication, [{type, "url"} | Opts]}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, Mount}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, L} = ice_test_helpers:get("/live", []),
        ?assertMatch({ok, <<"HTTP/1.0 200", _/binary>>}, L),
        ?assertMatch({ok, #{<<"action">> := <<"listener_add">>, <<"mount">> := <<"/live">>}}, ice_test_helpers:last_auth_post())
    end).

url_auth_down_test() ->
    Mount = [{'mount-name', "/live"}, {authentication, [{type, "url"}, {option, [{name, "listener_add"}, {value, "http://127.0.0.1:1/nope"}]}]}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, Mount}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        ?assertMatch({ok, <<"HTTP/1.0 401", _/binary>>}, ice_test_helpers:get("/live", []))
    end).
```

- [ ] **Step 2: Run** — FAIL.
- [ ] **Step 3: Implement.** htpasswd file is `user:md5hex` per line, matching the format `htpasswd -m` writes (Apache APR1 is a follow-up; document it). `allow_duplicate_users=0` rejects a second concurrent connection for the same user on that mount.
- [ ] **Step 4: URL auth.** POST `application/x-www-form-urlencoded` with `action`, `mount`, `server`, `port`, `user`, `pass`, `client`, `ip`, `agent`, plus `duration` on `listener_remove`. Any non-2xx or connection failure rejects. `headers`/`header_prefix` forward named client headers. `stream_auth` adds `admin`. Use `httpc` with a 5 s timeout; `inets` is started by `ice_sup`.
- [ ] **Step 5: Wire.** `ice_listen_conn` calls `ice_auth:listener/5` before sending headers; closes at `timelimit`. `ice_source` calls `ice_auth:source/4` when the mount has `stream_auth`. `mount_add`/`mount_remove` fire on source up/down.
- [ ] **Step 6: Run** — PASS. xref — PASS.
- [ ] **Step 7: Commit** `Add htpasswd and URL listener/source authentication`.

### Task 3: Relaying

**Files:**
- Create: `src/ice_relay.erl`, `src/ice_relay_master.erl`
- Modify: `src/ice_sup.erl`
- Test: `test/ice_relay_tests.erl`

**Interfaces:**
- Consumes: `ice_mount:attach/3`, `push/2`, `detach/1`, `ice_stats`, `ice_config`.
- Produces: `ice_relay:start_link/2` — `(Id :: term(), #{server, port, mount, local_mount, username, password, 'relay-shoutcast-metadata', 'on-demand'}) -> {ok, pid()} | {error, term()}`; one child per `<relay>`.
- Produces: `ice_relay_master:start_link/1` — `(#{'master-server', 'master-server-port', 'master-update-interval', 'master-username', 'master-password', 'relays-on-demand'}) -> {ok, pid()} | ignore`; `ignore` when no master configured.

- [ ] **Step 1: Failing test**

```erlang
specific_relay_test() ->
    ice_test_helpers:with_two_stations(fun(Up, Down) ->
        {ok, _} = ice_test_helpers:source(Up, <<"/remote">>, #{}),
        ok = ice_test_helpers:send_audio(Up, <<"/remote">>, <<"relayed">>),
        ok = ice_relay:start_specific(Down, #{server => "127.0.0.1", port => ice_test_helpers:port(Up),
                                              mount => <<"/remote">>, local_mount => <<"/local">>}),
        ?assertEqual(<<"relayed">>, ice_test_helpers:last_audio(Down, <<"/local">>, 20)),
        ?assertEqual(1, ice_stats:get(Down, source_relay_connections))
    end).

master_relay_test() ->
    ice_test_helpers:with_two_stations(fun(Up, Down) ->
        {ok, _} = ice_test_helpers:source(Up, <<"/x">>, #{}),
        {ok, _} = ice_test_helpers:source(Up, <<"/y">>, #{<<"hidden">> => <<"1">>}),
        ok = ice_relay_master:start(Down, #{'master-server' => "127.0.0.1", 'master-server-port' => ice_test_helpers:port(Up),
                                            'master-update-interval' => 1}),
        ?assertEqual([<<"/x">>], ice_test_helpers:await_mounts(Down, [<<"/x">>]))
    end).

on_demand_test() ->
    ice_test_helpers:with_two_stations(fun(Up, Down) ->
        ok = ice_relay:start_specific(Down, #{server => "127.0.0.1", port => ice_test_helpers:port(Up),
                                              mount => <<"/r">>, local_mount => <<"/od">>, 'on-demand' => "1"}),
        ?assertEqual([], ice_test_helpers:mounts(Down)),
        {ok, L} = ice_test_helpers:get(Down, "/od", []),
        ?assertMatch({ok, <<"HTTP/1.0 200", _/binary>>}, L),
        ?assertEqual([<<"/od">>], ice_test_helpers:mounts(Down))
    end).
```

- [ ] **Step 2: Run** — FAIL.
- [ ] **Step 3: Implement `ice_relay`.** A `gen_server` that connects as a listener (`GET mount` with `Icy-MetaData: 0`, Basic `username`/`password`), and on `200` attaches the local mount with `source_ip` = remote server and `user_agent` = remote `Server` header, then pushes every received body byte. On disconnect: retry after 5 s unless on-demand and no listeners.
- [ ] **Step 4: Implement `ice_relay_master`.** Every `master-update-interval`, `GET /admin/streamlist` on the master with `master-username`/`master-password` (default user `relay`); one line per mount; start a relay for each name not already relayed. `hidden` mounts are excluded by the master's response (Plan 2 Task 1 adds `streamlist`).
- [ ] **Step 5: On-demand.** No connection until the first `ice_mount:subscribe`; disconnects when `listeners` reaches 0.
- [ ] **Step 6: Run** — PASS. xref — PASS.
- [ ] **Step 7: Commit** `Pull relays from specific mounts and a master server`.

### Task 4: Fallback

**Files:**
- Modify: `src/ice_mount.erl`, `src/ice_listen_conn.erl`
- Test: `test/ice_fallback_tests.erl`

**Interfaces:**
- Produces: `ice_mount:fallback/1` — `(Mount) -> {ok, Next :: binary()} | none`; resolves `fallback-mount` through the chain, skipping mounts that are down, stopping at a webroot file name.
- Produces: `ice_mount:note_listener/2`, `forget_listener/2` for on-demand relays.

- [ ] **Step 1: Failing test**

```erlang
fallback_on_source_loss_test() ->
    M = [{mount-name, "/live"}, {'fallback-mount', "/backup"}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, S1} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, _} = ice_test_helpers:source(<<"/backup">>, #{}),
        {ok, L} = ice_test_helpers:listen(<<"/live">>),
        gen_tcp:close(S1),
        ?assertEqual(<<"/backup">>, ice_test_helpers:listener_mount(L, 20)),
        ?assertEqual(1, ice_stats:get({source, <<"/backup">>}, <<"listeners">>))
    end).

file_fallback_and_override_test() ->
    ok = file:write_file(filename:join(ice_test_helpers:webroot(), "fb.mp3"), <<"FALLBACK">>),
    M = [{'mount-name', "/live"}, {'fallback-mount', "fb.mp3"}, {'fallback-override', "1"}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, L} = ice_test_helpers:listen(<<"/live">>),
        {ok, Data} = gen_tcp:recv(L, 16, 2000),
        ?assertEqual(<<"FALLBACKFALLBACK">>, Data),  %% repeats
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        ?assertEqual(<<"/live">>, ice_test_helpers:listener_mount(L, 20))
    end).

cascade_test() ->
    Ms = [{mount, [{'mount-name', "/a"}, {'fallback-mount', "/b"}]},
          {mount, [{'mount-name', "/b"}, {'fallback-mount', "/c"}]}],
    ice_test_helpers:with_station([{'source-password', "pw"} | Ms], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/c">>, #{}),
        {ok, L} = ice_test_helpers:listen(<<"/a">>),
        ?assertEqual(<<"/c">>, ice_test_helpers:listener_mount(L, 20))
    end).
```

- [ ] **Step 2: Run** — FAIL.
- [ ] **Step 3: Implement.** On `detach`, the mount resolves `fallback/1` and sends each subscriber `{move, Next}` instead of `{mount_down, ...}`; with no fallback it sends `{mount_down, ...}`. On `subscribe` with no source, the listener handler tries the fallback chain before answering 404.
- [ ] **Step 4: File fallback.** A `fallback-mount` that names an existing file under `webroot` is streamed from the file, repeating at EOF. `fallback-override`: on `attach`, listeners currently on the fallback move back.
- [ ] **Step 5: `fallback-when-full`.** At `max_listeners`, new listeners go to the fallback instead of 503.
- [ ] **Step 6: Run** — PASS. xref — PASS.
- [ ] **Step 7: Commit** `Implement fallback mounts, files and override`.
