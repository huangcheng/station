# Icecast spec completeness — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Close the eight remaining gaps between the core and Icecast 2.4.4's configuration and mount behaviour, so a standard `icecast.xml` loads and behaves as documented.

**Architecture:** Every change is in `apps/ice`, the core, because each item is something Icecast itself does on the wire or in its config. Mount visibility is a stats-layer concern: a hidden mount's tree is marked and the public walkers skip it, while the admin API and the console still see it. `no-yp` follows Icecast's own mechanism, a sentinel on the mount's YP state. The TLS listener exists already; it gains the certificate and cipher settings and the config name Icecast uses. Settings with no meaning in a container or in OTP are parsed, so a standard config loads, and the ones that cannot apply say so in the log.

**Tech Stack:** Erlang/OTP 27+, `{deps, []}`; `xmerl`, `ssl`, `kernel`, `stdlib` only. eunit over real sockets.

**Spec:** the Icecast 2.4.4 documentation and source (`/tmp/icecast-src`, re-fetched from the tarball named in `docs/design.md`). The source wins where the two differ.

**Scope note:** `fallback-when-full` and `header-timeout` are already implemented, and the TLS listener already exists. This plan does not touch them beyond what Tasks 4 and 8 need.

## Global Constraints

- `apps/ice` obeys Icecast 2.4.4. Every name, default and behaviour here is taken from the 2.4.4 source; where a task names one, it is quoted from `src/cfgfile.c` or the module named.
- No new endpoint, header or config element that Icecast does not have.
- Four-space indent, `-spec` on every export, English user-visible strings, module prefix `ice_`.
- Config keys: hyphenated XML tags become underscore atoms (`relay_user`, `ssl_certificate`); attributes are read from attributes.
- Every task ends with `rebar3 eunit` and `rebar3 xref` green; the suite is run three times before committing.
- The sample config `apps/ice/config/icecast.xml` gains each new element, commented, as Icecast's own sample does.
- The ledger is `.superpowers/sdd/2025-12-25-01-spec-completeness/progress.md`; every deviation is a `Ruling:` line there.

## Review Focus

1. **A hidden mount with a listener already connected** — the listener keeps streaming; hiding changes only what the status pages show. Pinned in Task 1.
2. **`/admin/listmounts` with a hidden mount** — the admin API still lists it, as Icecast's does. Pinned in Task 1.
3. **`<no-yp>` with no `<yp-url>` configured** — nothing changes; the directory is already off. Pinned in Task 2.
4. **A `<ssl>` listener with no certificate** — the listener fails to start with a clear log line, rather than starting unencrypted. Pinned in Task 8.
5. **A standard `icecast.xml` that sets `chroot`, `user`, `threadpool`** — it loads unchanged; the station starts; one notice per inapplicable setting is logged. Pinned in Tasks 6 and 7.

---

### Task 1: `hidden` — a mount the public does not see

**Files:**
- Modify: `apps/ice/src/ice_config.erl` (parse `<hidden>` on a mount)
- Modify: `apps/ice/src/ice_stats.erl` (mark the tree hidden; public walkers skip it)
- Modify: `apps/ice/src/ice_mount.erl` (apply the setting when a source attaches)
- Test: `apps/ice/test/ice_hidden_tests.erl`

**Interfaces:**
- Consumes: `ice_config:mount/1`, `ice_stats:sources/0`, `ice_stats:source_map/1`, `ice_stats:icestats/0`.
- Produces: the mount setting `#{hidden := "0" | "1"}`, default `"0"`.
- Produces: `ice_stats:hide(binary()) -> ok` and `ice_stats:unhide(binary()) -> ok` — mark and unmark a mount's whole tree as hidden.
- Produces: `ice_stats:sources/0` and `icestats/0` omit hidden mounts; `ice_stats:all_sources/0` lists every mount, hidden or not.
- Consumes (already exists): `ice_admin:listmounts/0` switches to `all_sources/0`.

- [ ] **Step 1: Write the failing tests**

```erlang
hidden_test_() ->
    [{timeout, 20, {"a hidden mount is absent from the public pages", fun hidden_absent/0}},
     {timeout, 20, {"a hidden mount still streams, and the admin API lists it", fun hidden_streams/0}},
     {timeout, 20, {"hidden defaults to off", fun not_hidden_by_default/0}}].

hidden_absent() ->
    with_sources([{<<"/secret">>, [{<<"hidden">>, <<"1">>}]}, {<<"/open">>, []}], fun(Port) ->
        {ok, _, Status} = get(Port, <<"/status-json.xsl">>),
        ?assertNot(binary:match(Status, <<"/secret">>)),
        ?assertNotEqual(nomatch, binary:match(Status, <<"/open">>)),
        {ok, _, Xml} = get(Port, <<"/status.xsl">>),
        ?assertNot(binary:match(Xml, <<"/secret">>))
    end).

hidden_streams() ->
    with_sources([{<<"/secret">>, [{<<"hidden">>, <<"1">>}]}], fun(Port) ->
        %% a listener who knows the URL still gets audio
        {ok, L} = ice_test_helpers:listen(<<"/secret">>),
        ?assert(byte_size(collect(L, <<>>, erlang:monotonic_time(millisecond) + 2000)) > 10000),
        %% and the admin API, which authenticates, still lists it
        {ok, 200, _, Body} = admin(Port, <<"/admin/listmounts">>),
        ?assertNotEqual(nomatch, binary:match(Body, <<"/secret">>))
    end).
```

`with_sources/2` mounts each `(Mount, Settings)` pair through `ice_test_helpers` with the settings in a `<mount>` block; `admin/2` sends the admin credentials.

- [ ] **Step 2: Run it and see it fail**

Run: `rebar3 eunit --module=ice_hidden_tests`
Expected: `hidden_absent` fails — `/secret` is in the public status.

- [ ] **Step 3: Implement**

`ice_config`: `<hidden>` is a mount child, text `"0"` or `"1"`, default `"0"`. `ice_stats`: the source's tree gets a hidden flag; `hide/1` sets it for the mount, `unhide/1` clears it. `sources/0` filters on the flag; `all_sources/0` does not. `ice_mount`: on attach, `hide/1` when the setting is `"1"`, `unhide/1` otherwise; on detach, `unhide/1`, so a remount without the setting is visible.

- [ ] **Step 4: Run the tests and the suite**

Run: `rebar3 eunit --module=ice_hidden_tests` → all pass. `rebar3 eunit` three times → `0 failures`. `rebar3 xref` → clean.

- [ ] **Step 5: Commit**

```bash
git add apps/ice
git commit -m "Hide a mount from the public pages, as Icecast's hidden does"
```

### Task 2: `no-yp` — one mount off the directory

**Files:**
- Modify: `apps/ice/src/ice_config.erl`, `apps/ice/src/ice_yp.erl`
- Test: `apps/ice/test/ice_yp_tests.erl` (extended)

**Interfaces:**
- Consumes: `ice_yp:public/1`, which decides whether a mount is listed.
- Produces: the mount setting `#{no_yp := "0" | "1"}`. Icecast's rule (`cfgfile.c:730`): `no-yp` of `0` sets the sentinel, anything else clears it; the sentinel means "never list".

- [ ] **Step 1: Write the failing test**

```erlang
no_yp_keeps_a_mount_off_the_directory_test() ->
    with_directory(fun(Port) ->
        mount(Port, <<"/listed">>, []),
        mount(Port, <<"/quiet">>, [{<<"no-yp">>, <<"1">>}, {<<"public">>, <<"1">>}]),
        timer:sleep(1500),
        ?assert(listed(<<"/listed">>)),
        ?assertNot(listed(<<"/quiet">>))
    end).
```

- [ ] **Step 2: Run and see it fail**

Run: `rebar3 eunit --module=ice_yp_tests`
Expected: `/quiet` is listed.

- [ ] **Step 3: Implement**

`ice_config`: `<no-yp>` is a mount child, text, default `"0"`. `ice_yp:public/1`: when the setting is present and not `"0"`, answer `false` before any other rule, as the sentinel does.

- [ ] **Step 4: Run the tests and the suite** — as in Task 1.

- [ ] **Step 5: Commit**

```bash
git add apps/ice
git commit -m "Keep a mount off the directory, as Icecast's no-yp does"
```

### Task 3: `relay-user` — the relay's username

**Files:**
- Modify: `apps/ice/src/ice_config.erl`, `apps/ice/src/ice_client.erl` (the relay's handshake)
- Test: `apps/ice/test/ice_relay_tests.erl` (extended)

**Interfaces:**
- Consumes: the relay handshake, which already sends `relay-password`.
- Produces: the config key `relay_username`, default `"relay"` (`CONFIG_DEFAULT_MASTER_USERNAME`); it is sent as the Basic-auth user, with `relay-password` as the password.

- [ ] **Step 1: Write the failing test**

A relay is configured with `<relay-user>feeder</relay-user>`; the test's peer station requires Basic `feeder:<password>` on the relay's request and answers `401` to any other user.

- [ ] **Step 2: Run and see it fail** — the peer receives user `relay`.

- [ ] **Step 3: Implement** — the handshake reads `relay_username`; the default is `"relay"`.

- [ ] **Step 4: Run the tests and the suite** — as in Task 1.

- [ ] **Step 5: Commit**

```bash
git add apps/ice
git commit -m "Send the relay's username, as Icecast's relay-user does"
```

### Task 4: `<ssl>` — the element's name

**Files:**
- Modify: `apps/ice/src/ice_config.erl`
- Test: `apps/ice/test/ice_config_tests.erl` (extended)

**Interfaces:**
- Produces: `<ssl>` is accepted on a listen-socket as the exact synonym of the `tls` setting the listener reads. Icecast's element is `<ssl>` (`cfgfile.c:998`); the core's listener reads `tls`. Both are accepted; neither is removed.

- [ ] **Step 1: Write the failing test**

```erlang
ssl_element_enables_tls_test() ->
    {ok, _} = ice_config:load(write([{listen_socket, [{port, 0}, {ssl, "1"}]}])),
    [Socket] = ice_config:get(listen_sockets),
    ?assertEqual("1", maps:get(tls, Socket)).
```

- [ ] **Step 2: Run and see it fail** — `tls` is not in the socket map.

- [ ] **Step 3: Implement** — `listen_socket/1` maps an `ssl` child to the `tls` key when `tls` is absent.

- [ ] **Step 4: Run the tests and the suite** — as in Task 1.

- [ ] **Step 5: Commit**

```bash
git add apps/ice
git commit -m "Accept Icecast's ssl element on a listen-socket"
```

### Task 5: `mime-types` — content types for static files

**Files:**
- Create: `apps/ice/src/ice_mime.erl`
- Modify: `apps/ice/src/ice_config.erl`, `apps/ice/src/ice_web.erl`
- Test: `apps/ice/test/ice_mime_tests.erl`

**Interfaces:**
- Consumes: the paths setting, read from `<paths><mime-types>`.
- Produces: the config key `mime_types`, default `"/etc/mime.types"` (`CONFIG_DEFAULT` in `cfgfile.c:69`).
- Produces: `ice_mime:type(binary(), file:filename()) -> binary()` — the content type for a file served from webroot, from its extension, with `application/octet-stream` when unknown.
- Produces: the file's syntax, as Icecast reads it: lines of `type ext1 ext2 …`; `#` starts a comment.

- [ ] **Step 1: Write the failing tests**

```erlang
extension_types_test() ->
    ok = file:write_file(File, <<"audio/mpeg mp3 mpga\n# a comment\ntext/html html htm\n">>),
    ?assertEqual(<<"audio/mpeg">>, ice_mime:type(File, <<"x.mp3">>)),
    ?assertEqual(<<"text/html">>, ice_mime:type(File, <<"x.HTM">>)),
    ?assertEqual(<<"application/octet-stream">>, ice_mime:type(File, <<"x.unknown">>)).

no_file_is_octet_stream_test() ->
    ?assertEqual(<<"application/octet-stream">>, ice_mime:type(<<"/no/such/file">>, <<"x.mp3">>)).
```

`ice_mime:type/2` takes the mime-types file and the path, and reads the file once per call; caching comes with `ice_web`'s use of it.

- [ ] **Step 2: Run and see it fail** — `undef`.

- [ ] **Step 3: Implement** — `ice_mime` loads the file (cached; reloaded on config reload); `ice_web` uses it for a file served from webroot when the file exists, and its built-in map otherwise.

- [ ] **Step 4: Run the tests and the suite** — as in Task 1.

- [ ] **Step 5: Commit**

```bash
git add apps/ice
git commit -m "Serve static files with the content types from mime-types"
```

### Task 6: `chroot`, `user`, `group`, `changeowner` — parsed, with a notice

**Files:**
- Modify: `apps/ice/src/ice_config.erl`
- Test: `apps/ice/test/ice_config_tests.erl` (extended)

**Interfaces:**
- Produces: the config keys `chroot` (default `"0"`), `user`, `group` (defaults `undefined`), parsed from `<paths><chroot>`, `<changeowner><user>`, `<changeowner><group>`.
- Produces: one `logger:notice` per setting that is set, at load, saying it does not apply because the station runs unprivileged in its own root.

- [ ] **Step 1: Write the failing test**

```erlang
inapplicable_settings_load_with_a_notice_test() ->
    Config = write([{paths, [{chroot, "1"}, {changeowner, [{user, "ice"}, {group, "ice"}]}]}]),
    {ok, Warnings} = ice_config:load(Config),   %% the notices are the load's warnings
    ?assertEqual("1", maps:get(chroot, ice_config:get(paths))),
    ?assertEqual("ice", maps:get(user, ice_config:get(paths))),
    ?assertEqual("ice", maps:get(group, ice_config:get(paths))),
    ?assertEqual(3, length(Warnings)).
```

- [ ] **Step 2: Run and see it fail** — the keys are absent and the load has no warnings.

- [ ] **Step 3: Implement** — parse the three; collect a warning per one that is set.

- [ ] **Step 4: Run the tests and the suite** — as in Task 1.

- [ ] **Step 5: Commit**

```bash
git add apps/ice
git commit -m "Parse chroot, user and group, and say they do not apply"
```

### Task 7: `threadpool`, `so-sndbuf` — parsed, no effect

**Files:**
- Modify: `apps/ice/src/ice_config.erl`
- Test: `apps/ice/test/ice_config_tests.erl` (extended)

**Interfaces:**
- Produces: `threadpool_size` (default `4`, `CONFIG_DEFAULT_THREADPOOL_SIZE`) from the top-level `<threadpool>`; `so_sndbuf` from a listen-socket's `<so-sndbuf>` (`cfgfile.c:1018`). Both are stored and read by nothing.

- [ ] **Step 1: Write the failing test** — a config with both loads, and both keys hold their values.

- [ ] **Step 2: Run and see it fail.**

- [ ] **Step 3: Implement.**

- [ ] **Step 4: Run the tests and the suite** — as in Task 1.

- [ ] **Step 5: Commit**

```bash
git add apps/ice
git commit -m "Accept threadpool and so-sndbuf, which have no counterpart here"
```

### Task 8: `ssl-certificate` and `ssl-allowed-ciphers`

**Files:**
- Modify: `apps/ice/src/ice_config.erl`, `apps/ice/src/ice_listener.erl`
- Test: `apps/ice/test/ice_tls_tests.erl` (extended)

**Interfaces:**
- Consumes: the existing TLS listener and its test, which already generates a self-signed certificate (`openssl` is needed only for that).
- Produces: the config keys `ssl_certificate` and `ssl_allowed_ciphers`, from the top-level elements of those names (`cfgfile.c:1152`, `1155`).
- Produces: a `<ssl>` listener with `<ssl-certificate>` set starts TLS with that file; with no certificate it fails to start and logs why.

- [ ] **Step 1: Write the failing tests**

A `<ssl>` listener with `<ssl-certificate>` pointing at the test's certificate serves `https://`; one with no certificate does not start, and the log holds the reason.

- [ ] **Step 2: Run and see it fail.**

- [ ] **Step 3: Implement** — the listener reads both keys in its TLS options.

- [ ] **Step 4: Run the tests and the suite** — as in Task 1.

- [ ] **Step 5: Commit**

```bash
git add apps/ice
git commit -m "Read ssl-certificate and ssl-allowed-ciphers for the TLS listener"
```

---

## Closing

- [ ] The sample `apps/ice/config/icecast.xml` shows every new element, commented, in Icecast's own wording.
- [ ] `README.md` lists the settings that are accepted without effect, and why.
- [ ] Final gates: `rebar3 eunit` three times, `rebar3 xref`, `scripts/e2e-cluster.sh`.
