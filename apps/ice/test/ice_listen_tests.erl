%%% Listener side: ICY metadata framing, burst, 404, max-listeners, .m3u.
-module(ice_listen_tests).

-include_lib("eunit/include/eunit.hrl").

%% Eviction of a listener that never reads can wait on the socket's
%% send timeout (~5 s) rather than the mailbox backlog, which exceeds
%% eunit's default per-test timeout; each test gets 15 s.
listen_test_() ->
    [{timeout, 15, {"listen with ICY metadata", fun listen_with_meta/0}},
     {timeout, 15, {"no source gives 404", fun no_source/0}},
     {timeout, 15, {"max-listeners refuses the next", fun max_listeners/0}},
     {timeout, 15, {".m3u playlist", fun m3u/0}},
     {timeout, 120, {"slow listener evicted", fun slow_listener_evicted/0}},
     {timeout, 15, {"title seeded for a new listener", fun title_seeded_for_new_listener/0}}].

listen_with_meta() ->
    ice_test_helpers:with_station([{'source-password', "pw"}, {'mp3-metadata-interval', "16"}], fun() ->
        {ok, Src} = ice_test_helpers:source(<<"/live">>, #{}),
        %% Subscribe first so the audio arrives as live casts, framed with
        %% a running offset regardless of how TCP chunks the source's send.
        {ok, L} = ice_test_helpers:connect(),
        ok = gen_tcp:send(L, "GET /live HTTP/1.1\r\nHost: x\r\nIcy-MetaData: 1\r\n\r\n"),
        {ok, Head} = gen_tcp:recv(L, 0, 2000),
        ?assertMatch(<<"HTTP/1.0 200 OK\r\n", _/binary>>, Head),
        ?assertNotEqual(nomatch, binary:match(Head, <<"icy-metaint: 16\r\n">>)),
        ok = gen_tcp:send(Src, binary:copy(<<"x">>, 64)),
        %% 64 audio bytes framed: 16, zero meta byte, x4 = 68 bytes.
        {ok, Data} = gen_tcp:recv(L, 68, 3000),
        Expected = list_to_binary([binary:copy(<<"x">>, 16), 0 || _ <- lists:seq(1, 4)]),
        ?assertEqual(Expected, Data),
        ?assertEqual(1, ice_stats:get(listeners)),
        gen_tcp:close(L),
        gen_tcp:close(Src)
    end).

%% A title set before a listener connects is in that listener's first
%% metadata block: a late listener must hear what is playing now, not
%% only the next change.
title_seeded_for_new_listener() ->
    ice_test_helpers:with_station([{'source-password', "pw"}, {'mp3-metadata-interval', "16"}], fun() ->
        {ok, Src} = ice_test_helpers:source(<<"/live">>, #{}),
        ok = ice_mount:set_title(<<"/live">>, <<"Now Playing">>),
        {ok, L} = ice_test_helpers:connect(),
        ok = gen_tcp:send(L, "GET /live HTTP/1.1\r\nHost: x\r\nIcy-MetaData: 1\r\n\r\n"),
        {ok, _Head} = gen_tcp:recv(L, 0, 2000),
        ok = gen_tcp:send(Src, binary:copy(<<"x">>, 16)),
        %% 16 audio bytes, then one metadata block: length byte + padded text.
        {ok, Data} = gen_tcp:recv(L, 0, 3000),
        Expected = binary:match(Data, <<"StreamTitle='Now Playing';">>),
        ?assertNotEqual(nomatch, Expected),
        gen_tcp:close(L),
        gen_tcp:close(Src)
    end).

no_source() ->
    ice_test_helpers:with_station([], fun() ->
        {ok, L} = ice_test_helpers:connect(),
        ok = gen_tcp:send(L, "GET /nothing HTTP/1.1\r\nHost: x\r\n\r\n"),
        ?assertMatch({ok, <<"HTTP/1.0 404", _/binary>>}, gen_tcp:recv(L, 0, 2000))
    end).

max_listeners() ->
    M = [{'mount-name', "/live"}, {'max-listeners', "1"}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, A} = ice_test_helpers:connect(),
        ok = gen_tcp:send(A, "GET /live HTTP/1.1\r\n\r\n"),
        {ok, <<"HTTP/1.0 200 OK", _/binary>>} = gen_tcp:recv(A, 0, 2000),
        {ok, B} = ice_test_helpers:connect(),
        ok = gen_tcp:send(B, "GET /live HTTP/1.1\r\n\r\n"),
        ?assertMatch({ok, <<"HTTP/1.0 503", _/binary>>}, gen_tcp:recv(B, 0, 2000))
    end).

m3u() ->
    ice_test_helpers:with_station([{'source-password', "pw"}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, L} = ice_test_helpers:connect(),
        ok = gen_tcp:send(L, "GET /live.m3u HTTP/1.1\r\nHost: x\r\n\r\n"),
        {ok, Bin} = ice_test_helpers:recv_all(L, 2000),
        ?assertNotEqual(nomatch, binary:match(Bin, <<"Content-Type: audio/x-mpegurl">>)),
        ?assertNotEqual(nomatch, binary:match(Bin, <<"/live\r\n">>))
    end).

slow_listener_evicted() ->
    ice_test_helpers:with_station([{'source-password', "pw"}, {'queue-size', "1024"},
                                   {'burst-size', "65536"}], fun() ->
        {ok, Src} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, L} = ice_test_helpers:listen(<<"/live">>),
        %% Never read from L, and keep its receive buffer small.
        catch inet:setopts(L, [{recbuf, 4096}]),
        %% Live audio beyond what the socket can absorb reaches the
        %% listener's mailbox faster than it drains, and the backlog
        %% passes queue-size (the config keeps queue-size above burst-
        %% size, so a burst alone never does): a slow listener, as
        %% Icecast's "fallen too far behind" check finds. The write may
        %% instead time out (dropped, not counted); either way it is gone.
        %% Keep pushing until the listener is gone: how much the kernel
        %% absorbs before the backlog or a timed-out write evicts it varies
        %% (measured 512-768 KB here), so a fixed amount is not enough.
        ok = push_until_evicted(Src, 0),
        ok = ice_test_helpers:await(fun() -> ice_stats:get(listeners) end, 0, 500),
        ?assert(lists:member(ice_stats:get({slow_listeners, <<"/live">>}), [0, 1])),
        gen_tcp:close(L),
        gen_tcp:close(Src),
        %% The mount goes with its source; wait for it so the station is
        %% quiet before it is stopped.
        ice_test_helpers:await(fun() -> ice_mount:whereis_mount(<<"/live">>) =:= undefined end, true, 300)
    end).

%% 64 KB at a time until the listener count drops to zero, or 4 MB is
%% pushed: enough for any socket buffer, bounded so a bug cannot loop.
push_until_evicted(_Src, 64) ->
    ok;
push_until_evicted(Src, N) ->
    ok = gen_tcp:send(Src, binary:copy(<<"y">>, 65536)),
    case ice_stats:get(listeners) of
        0 -> ok;
        _ -> push_until_evicted(Src, N + 1)
    end.
