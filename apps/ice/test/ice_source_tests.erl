%%% SOURCE / PUT handshake: auth, ice-* headers, occupied mount, timeout.
-module(ice_source_tests).

-include_lib("eunit/include/eunit.hrl").

%% <sources> caps the number of mounts a node serves; a source past it
%% is refused with 403 "too many sources connected", as connection.c does.
source_limit_test() ->
    ice_test_helpers:with_station([{'source-password', "pw"}, {'sources', "1"}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/one">>, #{}),
        ?assertMatch({error, {source_rejected, <<"HTTP/1.0 403", _/binary>>}},
                     ice_test_helpers:source(<<"/two">>, #{})),
        %% The refusal carries Icecast's own text, and the tree counts one.
        {error, {source_rejected, Body}} = ice_test_helpers:source(<<"/three">>, #{}),
        ?assertNotEqual(nomatch, binary:match(Body, <<"too many sources connected">>)),
        Xml = iolist_to_binary(ice_stats:icestats()),
        ?assertNotEqual(nomatch, binary:match(Xml, <<"<sources>1</sources>">>))
    end).

source_test() ->
    ice_test_helpers:with_station([{'source-password', "pw"}], fun() ->
        {ok, S} = ice_test_helpers:connect(),
        ok = gen_tcp:send(S, ["SOURCE /live ICE/1.0\r\nAuthorization: Basic ",
                              ice_test_helpers:b64("source:pw"), "\r\nice-name: Test\r\n",
                              "ice-bitrate: 128\r\nContent-Type: audio/mpeg\r\n\r\n"]),
        ?assertMatch({ok, <<"HTTP/1.0 200 OK\r\n", _/binary>>}, gen_tcp:recv(S, 0, 2000)),
        ok = gen_tcp:send(S, <<"abc">>),
        ice_test_helpers:await(fun() -> ice_stats:get({bytes_read, <<"/live">>}) end, 3, 50),
        ?assertEqual(<<"Test">>, ice_stats:get({source, <<"/live">>}, <<"ice-name">>)),
        ?assertEqual(<<"128">>, ice_stats:get({source, <<"/live">>}, <<"ice-bitrate">>)),
        gen_tcp:close(S)
    end).

bad_password_test() ->
    ice_test_helpers:with_station([{'source-password', "pw"}], fun() ->
        {ok, S} = ice_test_helpers:connect(),
        ok = gen_tcp:send(S, ["SOURCE /live ICE/1.0\r\nAuthorization: Basic ",
                              ice_test_helpers:b64("source:nope"), "\r\n\r\n"]),
        ?assertMatch({ok, <<"HTTP/1.0 401", _/binary>>}, gen_tcp:recv(S, 0, 2000))
    end).

put_and_occupied_test() ->
    ice_test_helpers:with_station([{'source-password', "pw"}], fun() ->
        {ok, A} = ice_test_helpers:connect(),
        ok = gen_tcp:send(A, ["PUT /live HTTP/1.1\r\nHost: x\r\nAuthorization: Basic ",
                              ice_test_helpers:b64("source:pw"), "\r\n\r\n"]),
        {ok, <<"HTTP/1.0 200 OK\r\n\r\n">>} = gen_tcp:recv(A, 0, 2000),
        {ok, B} = ice_test_helpers:connect(),
        ok = gen_tcp:send(B, ["PUT /live HTTP/1.1\r\nHost: x\r\nAuthorization: Basic ",
                              ice_test_helpers:b64("source:pw"), "\r\n\r\n"]),
        ?assertMatch({ok, <<"HTTP/1.0 403", _/binary>>}, gen_tcp:recv(B, 0, 2000)),
        ?assertEqual(pong, ice_mount:ping(<<"/live">>))
    end).

source_timeout_test() ->
    ice_test_helpers:with_station([{'source-password', "pw"}, {'source-timeout', "1"}], fun() ->
        {ok, S} = ice_test_helpers:connect(),
        ok = gen_tcp:send(S, ["SOURCE /live ICE/1.0\r\nAuthorization: Basic ",
                              ice_test_helpers:b64("source:pw"), "\r\n\r\n"]),
        {ok, _} = gen_tcp:recv(S, 0, 2000),
        ?assertEqual(pong, ice_mount:ping(<<"/live">>)),
        ?assertEqual({error, closed}, gen_tcp:recv(S, 0, 3000)),
        ice_test_helpers:await(fun() -> ice_mount:whereis_mount(<<"/live">>) end, undefined, 50)
    end).

mount_password_test() ->
    M = [{'mount-name', "/live"}, {password, "mpw"}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, S} = ice_test_helpers:connect(),
        ok = gen_tcp:send(S, ["SOURCE /live ICE/1.0\r\nAuthorization: Basic ",
                              ice_test_helpers:b64("source:mpw"), "\r\n\r\n"]),
        ?assertMatch({ok, <<"HTTP/1.0 200 OK\r\n", _/binary>>}, gen_tcp:recv(S, 0, 2000)),
        {ok, T} = ice_test_helpers:connect(),
        ok = gen_tcp:send(T, ["SOURCE /live ICE/1.0\r\nAuthorization: Basic ",
                              ice_test_helpers:b64("source:pw"), "\r\n\r\n"]),
        ?assertMatch({ok, <<"HTTP/1.0 401", _/binary>>}, gen_tcp:recv(T, 0, 2000))
    end).
