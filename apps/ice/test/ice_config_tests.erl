%%% icecast.xml parsing: defaults, mount merge rules, safe reload.
-module(ice_config_tests).

-include_lib("eunit/include/eunit.hrl").

load_test() ->
    Path = ice_test_helpers:write_config([{hostname, "radio.example.com"}, {'source-password', "pw"}]),
    ?assertMatch({ok, _}, ice_config:load(Path)),
    ?assertEqual("radio.example.com", ice_config:get(hostname)),
    ?assertEqual(65536, maps:get(burst_size, ice_config:get(limits))).

broken_reload_keeps_old_test() ->
    ice_test_helpers:with_station([], fun() ->
        ?assertEqual("radio.example.com", ice_config:get(hostname)),
        Path = ice_test_helpers:config_path(),
        ok = file:write_file(Path, "<icecast><hostname>"),
        ?assertMatch({error, _}, ice_config:reload()),
        ?assertEqual("radio.example.com", ice_config:get(hostname))
    end).

default_mount_test() ->
    Cfg = ice_test_helpers:write_config([
        {mount, [{type, "default"}, {mp3_metadata_interval, "8192"}]}
    ]),
    {ok, _} = ice_config:load(Cfg),
    ?assertMatch({ok, #{mp3_metadata_interval := "8192"}}, ice_config:mount(<<"/anything">>)).

normal_mount_overrides_default_test() ->
    Cfg = ice_test_helpers:write_config([
        {mount, [{type, "default"}, {mp3_metadata_interval, "8192"}]},
        {mount, [{'mount-name', "/live"}, {'max-listeners', "5"}]}
    ]),
    {ok, _} = ice_config:load(Cfg),
    ?assertMatch({ok, #{max_listeners := "5"}}, ice_config:mount(<<"/live">>)),
    %% A normal mount does not inherit the default block's values.
    {ok, M} = ice_config:mount(<<"/live">>),
    ?assertEqual(undefined, maps:get(mp3_metadata_interval, M, undefined)).

hyphen_tags_test() ->
    Cfg = ice_test_helpers:write_config([{'source-password', "s"}, {'admin-password', "a"}]),
    {ok, _} = ice_config:load(Cfg),
    ?assertEqual("s", maps:get(source_password, ice_config:get(auth))),
    ?assertEqual("a", maps:get(admin_password, ice_config:get(auth))).

queue_size_below_burst_test() ->
    Cfg = ice_test_helpers:write_config([{'burst-size', "100"}, {'queue-size', "50"}]),
    {ok, _} = ice_config:load(Cfg),
    ?assertEqual(101, maps:get(queue_size, ice_config:get(limits))).

%% Icecast's element is <ssl> on a <listen-socket>; the listener reads
%% the setting as tls. Both names are accepted.
ssl_element_enables_tls_test() ->
    Path = ice_test_helpers:write_config([{listen_socket, [{port, 0}, {ssl, "1"}]}]),
    ?assertMatch({ok, _}, ice_config:load(Path)),
    [Socket] = ice_config:get(listen_sockets),
    ?assertEqual("1", maps:get(tls, Socket)).

tls_element_still_works_test() ->
    Path = ice_test_helpers:write_config([{listen_socket, [{port, 0}, {tls, "1"}]}]),
    ?assertMatch({ok, _}, ice_config:load(Path)),
    [Socket] = ice_config:get(listen_sockets),
    ?assertEqual("1", maps:get(tls, Socket)).

%% <security><chroot>, and <changeowner><user>/<group>, are read, as
%% Icecast reads them, and each setting that is on draws one notice:
%% the station runs unprivileged in its own root, so they do not apply.
security_settings_load_with_a_notice_test() ->
    Security = [{chroot, "1"}, {changeowner, [{user, "ice"}, {group, "ice"}]}],
    Path = ice_test_helpers:write_config([{security, Security}]),
    {ok, Warnings} = ice_config:load(Path),
    Sec = ice_config:get(security),
    ?assertEqual("1", maps:get(chroot, Sec)),
    ?assertMatch(#{user := "ice", group := "ice"}, maps:get(changeowner, Sec)),
    ?assertEqual(3, length(Warnings)),
    [?assertNotEqual(nomatch, binary:match(iolist_to_binary(W), <<"does not apply">>)) || W <- Warnings].

security_absent_sets_nothing_test() ->
    Path = ice_test_helpers:write_config([]),
    {ok, Warnings} = ice_config:load(Path),
    ?assertEqual("0", maps:get(chroot, ice_config:get(security))),
    ?assertEqual([], Warnings).

%% <threadpool> and a listen-socket's <so-sndbuf> are read and kept,
%% as a standard config expects; neither has a counterpart here, so
%% nothing reads them. The defaults are Icecast's.
tuning_settings_are_kept_test() ->
    Path = ice_test_helpers:write_config([{threadpool, "8"},
                                         {listen_socket, [{port, 0}, {'so-sndbuf', "65536"}]}]),
    {ok, _} = ice_config:load(Path),
    ?assertEqual(8, ice_config:get(threadpool_size)),
    [Socket] = ice_config:get(listen_sockets),
    ?assertEqual(65536, maps:get(so_sndbuf, Socket)).

tuning_settings_have_icecast_defaults_test() ->
    Path = ice_test_helpers:write_config([{listen_socket, [{port, 0}]}]),
    {ok, _} = ice_config:load(Path),
    ?assertEqual(4, ice_config:get(threadpool_size)),
    [Socket] = ice_config:get(listen_sockets),
    ?assertNot(maps:is_key(so_sndbuf, Socket)).

%% With both <tls> and <ssl>, tls wins, whichever order they appear in:
%% the rule may not depend on the map's iteration order.
tls_wins_over_ssl_whichever_order_test() ->
    %% tls holds "tls-wins" in both orders, ssl holds "ssl-loses"
    lists:foreach(fun(Children) ->
        Path = ice_test_helpers:write_config([{listen_socket, [{port, 0} | Children]}]),
        ?assertMatch({ok, _}, ice_config:load(Path)),
        [Socket] = ice_config:get(listen_sockets),
        ?assertEqual("tls-wins", maps:get(tls, Socket))
    end, [[{tls, "tls-wins"}, {ssl, "ssl-loses"}],
          [{ssl, "ssl-loses"}, {tls, "tls-wins"}]]).

%% With neither, no tls key is added; with <ssl> alone, the key stays
%% beside tls, as a hook reading listen_sockets may look for it.
ssl_key_is_kept_beside_tls_test() ->
    Path = ice_test_helpers:write_config([{listen_socket, [{port, 0}]}]),
    ?assertMatch({ok, _}, ice_config:load(Path)),
    [Plain] = ice_config:get(listen_sockets),
    ?assertNot(maps:is_key(tls, Plain)),
    Path2 = ice_test_helpers:write_config([{listen_socket, [{port, 0}, {ssl, "1"}]}]),
    ?assertMatch({ok, _}, ice_config:load(Path2)),
    [Ssl] = ice_config:get(listen_sockets),
    ?assertEqual("1", maps:get(tls, Ssl)),
    ?assertEqual("1", maps:get(ssl, Ssl)).

%% <paths><ssl-certificate> and <tls-certificate>: tls wins when both
%% are named, as on a listen-socket.
paths_tls_wins_over_ssl_test() ->
    Path = ice_test_helpers:write_config([{paths, [{'ssl-certificate', "a.pem"}, {'tls-certificate', "b.pem"}]}]),
    ?assertMatch({ok, _}, ice_config:load(Path)),
    ?assertEqual("b.pem", maps:get(tls_certificate, ice_config:get(paths))).

%% An empty <chroot/> is unset, and draws no notice: as <chroot>0</chroot>,
%% and as an empty <changeowner> user or group. Each setting that is on
%% draws exactly one.
inapplicable_notices_count_what_is_set_test() ->
    {ok, None} = ice_config:load(ice_test_helpers:write_config([{security, [{chroot, ""}]}])),
    ?assertEqual([], None),
    {ok, Zero} = ice_config:load(ice_test_helpers:write_config([{security, [{chroot, "0"}]}])),
    ?assertEqual([], Zero),
    {ok, One} = ice_config:load(ice_test_helpers:write_config(
                 [{security, [{changeowner, [{user, "ice"}]}]}])),
    ?assertEqual(1, length(One)),
    {ok, Two} = ice_config:load(ice_test_helpers:write_config(
                 [{security, [{changeowner, [{user, ""}, {group, "ice"}]}]}])),
    ?assertEqual(1, length(Two)).

%% <threadpool> and <so-sndbuf> are read and never used, so a value
%% that is empty or not a number must not refuse the whole config.
inert_settings_parse_leniently_test() ->
    Path = ice_test_helpers:write_config([{threadpool, ""}, {listen_socket, [{port, 0}, {'so-sndbuf', "big"}]}]),
    ?assertMatch({ok, _}, ice_config:load(Path)),
    %% the default is kept, not the raw text
    ?assertEqual(4, ice_config:get(threadpool_size)),
    [Socket] = ice_config:get(listen_sockets),
    ?assertNot(maps:is_key(so_sndbuf, Socket)),
    %% a number is still read as one
    ?assertMatch({ok, _}, ice_config:load(ice_test_helpers:write_config(
                             [{threadpool, "8"}, {listen_socket, [{port, 0}, {'so-sndbuf', "4096"}]}]))),
    ?assertEqual(8, ice_config:get(threadpool_size)),
    [Socket2] = ice_config:get(listen_sockets),
    ?assertEqual(4096, maps:get(so_sndbuf, Socket2)).
