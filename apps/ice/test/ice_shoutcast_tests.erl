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

shoutcast_metadata_test_() ->
    [{timeout, 15, {"shoutcast metadata update", fun shoutcast_metadata/0}}].

shoutcast_metadata() ->
    ice_test_helpers:with_station([{listen_socket, [{port, 0}, {'shoutcast-mount', "/sc"}]}], fun() ->
        {ok, S} = ice_test_helpers:shoutcast_source(<<"/sc">>),
        %% The source's ICY 200 OK precedes its attach. A real DSP sends
        %% metadata long after it connects; the test waits for the mount, or
        %% its update races the attach and is rightly refused.
        ice_test_helpers:await(fun() -> is_pid(ice_mount:whereis_mount(<<"/sc">>)) end, true, 250),
        {ok, M} = gen_tcp:connect({127, 0, 0, 1}, ice_test_helpers:port(), [binary, {active, false}], 2000),
        ok = gen_tcp:send(M, ["POST /admin.cgi?pass=hackme&mode=updinfo&song=New+Song HTTP/1.0\r\n",
                              "Host: x\r\nUser-Agent: DSP\r\n\r\n"]),
        ?assertMatch({ok, <<"HTTP/1.0 200 OK", _/binary>>}, gen_tcp:recv(M, 0, 2000)),
        ice_test_helpers:await(fun() -> ice_stats:get({source, <<"/sc">>}, <<"title">>) end, <<"New Song">>, 250),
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

%% Icecast's names: <ssl> on the socket, <ssl-certificate> and
%% <ssl-allowed-ciphers> at the top level. A TLS source connects
%% through them.
icecast_ssl_names_test() ->
    Cert = ice_test_helpers:self_signed_cert(),
    Config = [{listen_socket, [{port, 0}, {'bind-address', "127.0.0.1"}, {ssl, "1"}]},
              {'ssl-certificate', Cert},
              {'ssl-allowed-ciphers', "TLS_AES_128_GCM_SHA256"}],
    ice_test_helpers:with_station(Config, fun() ->
        {ok, S} = ssl:connect({127, 0, 0, 1}, ice_test_helpers:port(),
                              [binary, {active, false}, {verify, verify_none}], 3000),
        ok = ssl:send(S, ["SOURCE /tls ICE/1.0\r\nAuthorization: Basic ",
                          ice_test_helpers:b64("source:hackme"), "\r\n\r\n"]),
        ?assertMatch({ok, <<"HTTP/1.0 200 OK", _/binary>>}, ssl:recv(S, 0, 2000)),
        ?assertEqual(pong, ice_mount:ping(<<"/tls">>)),
        ssl:close(S)
    end).

%% A <ssl> listener with no certificate is refused, and the reason names
%% the missing file, rather than the listener starting unencrypted or
%% failing on an empty path.
ssl_without_certificate_test() ->
    Config = ice_test_helpers:write_config(
               [{listen_socket, [{port, 0}, {'bind-address', "127.0.0.1"}, {ssl, "1"}]}]),
    {ok, _} = ice_config:load(Config),
    %% a listener that cannot listen makes its init fail, with the reason
    R = (catch gen_server:start_link(ice_listener, #{tls => "1", bind_address => "127.0.0.1"}, [])),
    ?assertMatch({error, {{tls_no_certificate, _}, _}}, R),
    ?assertNotMatch({error, {{options, _}, _}}, R),
    ?assertNotMatch({error, {{certfile, _}, _}}, R),
    %% the reason names the element the operator needs
    {error, {{tls_no_certificate, Why}, _}} = R,
    ?assertNotEqual(nomatch, binary:match(iolist_to_binary(Why), <<"ssl-certificate">>)),
    {ok, _} = ice_config:load(ice_test_helpers:write_config([])).

%% An empty <ssl-certificate/> is refused with the same reason as a
%% missing one: an empty path would reach ssl:listen and fail there,
%% opaquely.
ssl_with_empty_certificate_test() ->
    Config = ice_test_helpers:write_config(
               [{paths, [{'ssl-certificate', ""}]},
                {listen_socket, [{port, 0}, {'bind-address', "127.0.0.1"}, {ssl, "1"}]}]),
    {ok, _} = ice_config:load(Config),
    R = (catch gen_server:start_link(ice_listener, #{tls => "1", bind_address => "127.0.0.1"}, [])),
    ?assertMatch({error, {{tls_no_certificate, _}, _}}, R),
    ?assertNotMatch({error, {{certfile, _}, _}}, R),
    ?assertNotMatch({error, {{options, _}, _}}, R),
    {ok, _} = ice_config:load(ice_test_helpers:write_config([])).

%% An empty <ssl-allowed-ciphers/> is no list: {ciphers, []} would be
%% refused by ssl:listen as an option error. With a certificate, the
%% listener starts, on the default list.
ssl_with_empty_ciphers_test() ->
    Cert = ice_test_helpers:self_signed_cert(),
    Config = ice_test_helpers:write_config(
               [{paths, [{'ssl-certificate', Cert}, {'ssl-allowed-ciphers', ""}]},
                {listen_socket, [{port, 0}, {'bind-address', "127.0.0.1"}, {ssl, "1"}]}]),
    {ok, _} = ice_config:load(Config),
    R = (catch gen_server:start_link(ice_listener, #{tls => "1", bind_address => "127.0.0.1"}, [])),
    ?assertMatch({ok, _}, R),
    {ok, Pid} = R,
    gen_server:stop(Pid),
    {ok, _} = ice_config:load(ice_test_helpers:write_config([])).

%% A metadata update for a mount that is not on air is not a success. The
%% Shoutcast route answered 200 whatever happened, so an update that raced
%% the source's own attach was dropped with no word to the client.
admin_cgi_without_a_mount_is_not_200_test() ->
    ice_test_helpers:with_station([{listen_socket, [{port, 0}, {'shoutcast-mount', "/sc"}]}], fun() ->
        {ok, M} = gen_tcp:connect({127, 0, 0, 1}, ice_test_helpers:port(), [binary, {active, false}], 2000),
        ok = gen_tcp:send(M, ["POST /admin.cgi?pass=hackme&mode=updinfo&song=Early HTTP/1.0\r\n",
                              "Host: x\r\nUser-Agent: DSP\r\n\r\n"]),
        {ok, Reply} = gen_tcp:recv(M, 0, 2000),
        %% admin.c: "Source does not exist", a 400
        ?assertNotEqual(nomatch, binary:match(Reply, <<"400">>)),
        ?assertNotEqual(nomatch, binary:match(Reply, <<"Source does not exist">>)),
        ?assertEqual(nomatch, binary:match(Reply, <<"200 OK">>)),
        gen_tcp:close(M)
    end).
