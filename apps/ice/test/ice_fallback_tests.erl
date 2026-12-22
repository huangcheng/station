%%% Fallback behaviour, aligned to the docs' fallback-mount,
%%% fallback-override and fallback-when-full.
-module(ice_fallback_tests).

-include_lib("eunit/include/eunit.hrl").

recv_at_least(L, N, Timeout) ->
    recv_at_least(L, N, Timeout, <<>>).

recv_at_least(_L, N, _Timeout, Acc) when byte_size(Acc) >= N -> {ok, Acc};
recv_at_least(L, N, Timeout, Acc) ->
    case gen_tcp:recv(L, 0, Timeout) of
        {ok, D} -> recv_at_least(L, N, Timeout, <<Acc/binary, D/binary>>);
        E -> E
    end.

fallback_on_source_loss_test() ->
    Ms = [{mount, [{'mount-name', "/live"}, {'fallback-mount', "/backup"}]}],
    ice_test_helpers:with_station([{'source-password', "pw"} | Ms], fun() ->
        {ok, S1} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, _S2} = ice_test_helpers:source(<<"/backup">>, #{}),
        {ok, L} = ice_test_helpers:listen(<<"/live">>),
        gen_tcp:close(S1),
        ice_test_helpers:await(fun() -> ice_stats:get({listeners, <<"/backup">>}) end, 1, 100),
        ?assertEqual(0, ice_stats:get({listeners, <<"/live">>}))
    end).

connect_while_down_test() ->
    Ms = [{mount, [{'mount-name', "/live"}, {'fallback-mount', "/backup"}]}],
    ice_test_helpers:with_station([{'source-password', "pw"} | Ms], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/backup">>, #{}),
        %% /live has no source: a listener for it lands on /backup.
        {ok, L} = ice_test_helpers:connect(),
        ok = gen_tcp:send(L, "GET /live HTTP/1.1\r\n\r\n"),
        ?assertMatch({ok, <<"HTTP/1.0 200 OK", _/binary>>}, gen_tcp:recv(L, 0, 2000)),
        ?assertEqual(1, ice_stats:get({listeners, <<"/backup">>}))
    end).

cascade_test() ->
    Ms = [{mount, [{'mount-name', "/a"}, {'fallback-mount', "/b"}]},
          {mount, [{'mount-name', "/b"}, {'fallback-mount', "/c"}]}],
    ice_test_helpers:with_station([{'source-password', "pw"} | Ms], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/c">>, #{}),
        {ok, L} = ice_test_helpers:connect(),
        ok = gen_tcp:send(L, "GET /a HTTP/1.1\r\n\r\n"),
        ?assertMatch({ok, <<"HTTP/1.0 200 OK", _/binary>>}, gen_tcp:recv(L, 0, 2000)),
        ?assertEqual(1, ice_stats:get({listeners, <<"/c">>}))
    end).

no_fallback_disconnects_test() ->
    ice_test_helpers:with_station([{'source-password', "pw"}], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, L} = ice_test_helpers:listen(<<"/live">>),
        gen_tcp:close(S),
        ?assertEqual({error, closed}, gen_tcp:recv(L, 0, 3000))
    end).

file_fallback_repeats_test() ->
    M = [{'mount-name', "/live"}, {'fallback-mount', "fb.mp3"}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M},
                                   {web_files, [{"fb.mp3", <<"FALLBACK">>}]}], fun() ->
        {ok, L} = ice_test_helpers:connect(),
        ok = gen_tcp:send(L, "GET /live HTTP/1.1\r\n\r\n"),
        {ok, <<"HTTP/1.0 200 OK", _/binary>>} = gen_tcp:recv(L, 0, 2000),
        %% The file plays and repeats: at least two copies arrive.
        {ok, Data} = recv_at_least(L, 18, 3000),
        ?assertNotEqual(nomatch, binary:match(Data, <<"FALLBACKFALLBACK">>))
    end).

fallback_override_test() ->
    M = [{'mount-name', "/live"}, {'fallback-mount', "fb.mp3"}, {'fallback-override', "1"}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M},
                                   {web_files, [{"fb.mp3", <<"FALLBACK">>}]}], fun() ->
        {ok, L} = ice_test_helpers:connect(),
        ok = gen_tcp:send(L, "GET /live HTTP/1.1\r\n\r\n"),
        {ok, _} = gen_tcp:recv(L, 0, 2000),
        ?assertEqual(1, ice_stats:get(listeners)),
        %% A source returns: the listener is pulled back onto /live.
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        ok = gen_tcp:send(S, <<"LIVE">>),
        ice_test_helpers:await(fun() -> ice_stats:get({listeners, <<"/live">>}) end, 1, 100),
        gen_tcp:close(S)
    end).

fallback_when_full_test() ->
    Ms = [{mount, [{'mount-name', "/live"}, {'fallback-mount', "/backup"}, {'max-listeners', "1"},
                   {'fallback-when-full', "1"}]}],
    ice_test_helpers:with_station([{'source-password', "pw"} | Ms], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, _} = ice_test_helpers:source(<<"/backup">>, #{}),
        {ok, A} = ice_test_helpers:listen(<<"/live">>),
        {ok, B} = ice_test_helpers:connect(),
        ok = gen_tcp:send(B, "GET /live HTTP/1.1\r\n\r\n"),
        ?assertMatch({ok, <<"HTTP/1.0 200 OK", _/binary>>}, gen_tcp:recv(B, 0, 2000)),
        ?assertEqual(1, ice_stats:get({listeners, <<"/backup">>}))
    end).

admin_fallbacks_test() ->
    ice_test_helpers:with_station([{'source-password', "pw"}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, _} = ice_test_helpers:source(<<"/backup">>, #{}),
        {ok, R} = ice_test_helpers:request("GET /admin/fallbacks?mount=/live&fallback=/backup",
                                            [ice_test_helpers:basic("admin", "hackme")]),
        ?assertNotEqual(nomatch, binary:match(R, <<"<return>1</return>">>)),
        {ok, L} = ice_test_helpers:listen(<<"/live">>),
        {ok, _} = ice_test_helpers:request("GET /admin/killsource?mount=/live", [ice_test_helpers:basic("admin", "hackme")]),
        ice_test_helpers:await(fun() -> ice_stats:get({listeners, <<"/backup">>}) end, 1, 100),
        gen_tcp:close(L)
    end).
