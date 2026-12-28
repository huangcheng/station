%%% IP allow/deny lists and mount aliases.
-module(ice_acl_tests).

-include_lib("eunit/include/eunit.hrl").

deny_ip_test() ->
    Deny = ice_test_helpers:tmpfile("deny"),
    ok = file:write_file(Deny, <<"127.0.0.1\n">>),
    ice_test_helpers:with_station([{'deny-ip', Deny}], fun() ->
        {ok, S} = ice_test_helpers:connect(),
        ok = gen_tcp:send(S, "GET /status.xsl HTTP/1.1\r\n\r\n"),
        ?assertEqual({error, closed}, gen_tcp:recv(S, 0, 2000))
    end).

allow_ip_test() ->
    Allow = ice_test_helpers:tmpfile("allow"),
    ok = file:write_file(Allow, <<"10.0.0.1\n">>),
    ice_test_helpers:with_station([{'allow-ip', Allow}], fun() ->
        {ok, S} = ice_test_helpers:connect(),
        ok = gen_tcp:send(S, "GET /status.xsl HTTP/1.1\r\n\r\n"),
        ?assertEqual({error, closed}, gen_tcp:recv(S, 0, 2000))
    end).

allow_ip_passes_test() ->
    Allow = ice_test_helpers:tmpfile("allow"),
    ok = file:write_file(Allow, <<"127.0.0.1\n192.0.2.5\n">>),
    ice_test_helpers:with_station([{'allow-ip', Allow}], fun() ->
        {ok, S} = ice_test_helpers:connect(),
        ok = gen_tcp:send(S, "GET /nothing HTTP/1.1\r\n\r\n"),
        ?assertMatch({ok, <<"HTTP/1.0 404", _/binary>>}, gen_tcp:recv(S, 0, 2000))
    end).

deny_file_reload_test() ->
    Deny = ice_test_helpers:tmpfile("deny"),
    ok = file:write_file(Deny, <<"10.0.0.1\n">>),
    ice_test_helpers:with_station([{'deny-ip', Deny}], fun() ->
        {ok, S1} = ice_test_helpers:connect(),
        ok = gen_tcp:send(S1, "GET /nothing HTTP/1.1\r\n\r\n"),
        ?assertMatch({ok, <<"HTTP/1.0 404", _/binary>>}, gen_tcp:recv(S1, 0, 2000)),
        gen_tcp:close(S1),
        %% Add ourselves to the deny list; the next connection is dropped.
        ok = file:write_file(Deny, <<"127.0.0.1\n">>),
        timer:sleep(1100),
        {ok, S2} = ice_test_helpers:connect(),
        ok = gen_tcp:send(S2, "GET /nothing HTTP/1.1\r\n\r\n"),
        ?assertEqual({error, closed}, gen_tcp:recv(S2, 0, 2000))
    end).

alias_test() ->
    ice_test_helpers:with_station([{'source-password', "pw"},
                                   {alias, [{source, "/live"}, {dest, "/alias"}]}], fun() ->
        %% the source connects to the real mount (the alias's destination);
        %% a listener on the alias (its source) is served from it
        {ok, _} = ice_test_helpers:source(<<"/alias">>, #{}),
        {ok, L} = ice_test_helpers:connect(),
        ok = gen_tcp:send(L, "GET /live HTTP/1.1\r\n\r\n"),
        ?assertMatch({ok, <<"HTTP/1.0 200 OK", _/binary>>}, gen_tcp:recv(L, 0, 2000))
    end).
