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
