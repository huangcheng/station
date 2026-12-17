%%% Shoutcast v1 source protocol and TLS listen sockets.
-module(ice_shoutcast_tests).

-include_lib("eunit/include/eunit.hrl").

shoutcast_source_test() ->
    ice_test_helpers:with_station([{listen_socket, [{port, 0}, {'shoutcast-mount', "/sc"}]}], fun() ->
        Base = ice_test_helpers:port(),
        {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Base, [binary, {active, false}], 2000),
        ok = gen_tcp:send(S, <<"hackme\r\n">>),
        ?assertMatch({ok, <<"ICY 200 OK\r\n">>}, gen_tcp:recv(S, 12, 2000)),
        ok = gen_tcp:send(S, ["icy-name: SC\r\nicy-genre: Rock\r\nicy-br: 128\r\n",
                              "icy-url: http://radio.example.com\r\ncontent-type: audio/mpeg\r\n\r\n"]),
        ice_test_helpers:await(fun() -> ice_mount:whereis_mount(<<"/sc">>) =/= undefined end, true, 100),
        ?assertEqual(pong, ice_mount:ping(<<"/sc">>)),
        ?assertEqual(<<"SC">>, ice_stats:get({source, <<"/sc">>}, <<"icy-name">>)),
        ok = gen_tcp:send(S, <<"audio">>),
        ice_test_helpers:await(fun() -> ice_stats:get({bytes_read, <<"/sc">>}) end, 5, 50),
        gen_tcp:close(S)
    end).

shoutcast_bad_password_test() ->
    ice_test_helpers:with_station([{listen_socket, [{port, 0}, {'shoutcast-mount', "/sc"}]}], fun() ->
        {ok, S} = gen_tcp:connect({127, 0, 0, 1}, ice_test_helpers:port(), [binary, {active, false}], 2000),
        ok = gen_tcp:send(S, <<"nope\r\n">>),
        ?assertMatch({ok, <<"ICY 401", _/binary>>}, gen_tcp:recv(S, 0, 2000)),
        ?assertEqual(undefined, ice_mount:whereis_mount(<<"/sc">>))
    end).

shoutcast_metadata_test() ->
    ice_test_helpers:with_station([{listen_socket, [{port, 0}, {'shoutcast-mount', "/sc"}]}], fun() ->
        {ok, S} = ice_test_helpers:shoutcast_source(<<"/sc">>),
        {ok, M} = gen_tcp:connect({127, 0, 0, 1}, ice_test_helpers:port(), [binary, {active, false}], 2000),
        ok = gen_tcp:send(M, ["POST /admin.cgi?pass=hackme&mode=updinfo&song=New+Song HTTP/1.0\r\n",
                              "Host: x\r\nUser-Agent: DSP\r\n\r\n"]),
        ?assertMatch({ok, <<"HTTP/1.0 200 OK", _/binary>>}, gen_tcp:recv(M, 0, 2000)),
        ice_test_helpers:await(fun() -> ice_stats:get({source, <<"/sc">>}, <<"title">>) end, <<"New Song">>, 50),
        gen_tcp:close(M),
        gen_tcp:close(S)
    end).

tls_listener_test() ->
    Cert = ice_test_helpers:self_signed_cert(),
    ice_test_helpers:with_station([{listen_socket, [{port, 0}, {'bind-address', "127.0.0.1"}, {tls, "1"}]},
                                   {'tls-certificate', Cert}], fun() ->
        {ok, S} = ssl:connect({127, 0, 0, 1}, ice_test_helpers:port(),
                              [binary, {active, false}, {verify, verify_none}], 3000),
        ok = ssl:send(S, ["SOURCE /tls ICE/1.0\r\nAuthorization: Basic ",
                          ice_test_helpers:b64("source:hackme"), "\r\n\r\n"]),
        ?assertMatch({ok, <<"HTTP/1.0 200 OK", _/binary>>}, ssl:recv(S, 0, 2000)),
        ?assertEqual(pong, ice_mount:ping(<<"/tls">>)),
        ssl:close(S)
    end).
