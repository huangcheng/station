%%% Pull relaying: specific mount and master-slave, aligned to Icecast 2.4.4
%%% slave.c (GET /admin/streamlist.txt with the relay credentials) and the
%%% documentation's <relay> and master-* settings.
-module(ice_relay_tests).

-include_lib("eunit/include/eunit.hrl").

%% A listener asking for an on-demand relay's mount must get a 404, not a
%% dropped connection, even while a relay child is restarting: the
%% supervisor lists such a child with pid undefined, and a call to
%% undefined would crash the listener's process.
wake_survives_restarting_relay_test() ->
    ice_test_helpers:with_station([{'relay-password', "pw"},
                                   {relay, [{mount, "/remote"}, {'local-mount', "/r"}]}], fun() ->
        %% Kill one relay child so the supervisor restarts it; for a
        %% moment its pid is undefined in which_children.
        [exit(P, kill) || {_, P, _, _} <- supervisor:which_children(ice_relay_sup), is_pid(P)],
        %% Whatever state the children are in, wake must answer.
        R = (catch ice_relay:wake(<<"/r">>)),
        ?assert(lists:member(R, [true, false]))
    end).

%% Two stations in one VM: the master listens on the first socket, the
%% slave is a second ice application instance. Because the app registers
%% names globally we run the slave as a separate OTP application via a
%% distinct listener port and the relay config pointing at the master.
%% Simplest reliable harness: the "master" is a bare TCP stub speaking
%% just enough Icecast, which is also how the docs describe relaying a
%% non-Icecast upstream.

%% A stub upstream: answers GET /remote with ICY headers then streams the
%% body it is told to send, and GET /admin/streamlist.txt with the list.
start_upstream(Mounts) ->
    {ok, Listen} = gen_tcp:listen(0, [binary, {packet, raw}, {active, false}, {reuseaddr, true}]),
    {ok, Port} = inet:port(Listen),
    spawn(fun() -> upstream_accept(Listen, Mounts) end),
    Port.

upstream_accept(Listen, Mounts) ->
    case gen_tcp:accept(Listen) of
        {ok, S} ->
            Pid = spawn(fun() -> upstream_conn(S, Mounts) end),
            gen_tcp:controlling_process(S, Pid),
            upstream_accept(Listen, Mounts);
        {error, _} -> ok
    end.

upstream_conn(S, Mounts) ->
    case gen_tcp:recv(S, 0, 2000) of
        {ok, Req} ->
            case binary:match(Req, <<"/admin/streamlist.txt">>) of
                nomatch ->
                    ok = gen_tcp:send(S, ["HTTP/1.0 200 OK\r\nContent-Type: audio/mpeg\r\n",
                                          "icy-name: Upstream\r\n\r\n"]),
                    %% A little audio, then keep the connection open.
                    gen_tcp:send(S, <<"relayed-audio">>),
                    receive stop -> ok after 10000 -> ok end;
                _ ->
                    ok = gen_tcp:send(S, [["HTTP/1.0 200 OK\r\nContent-Type: text/plain\r\n\r\n"],
                                          [[M, <<"\n">>] || M <- Mounts]])
            end,
            gen_tcp:close(S);
        _ ->
            ok
    end.

specific_relay_test() ->
    Port = start_upstream([<<"/remote">>]),
    Relay = [{server, "127.0.0.1"}, {port, Port}, {mount, "/remote"}, {'local-mount', "/local"}],
    ice_test_helpers:with_station([{'relay-password', "pw"}, {relay, Relay}], fun() ->
        ice_test_helpers:await(fun() -> ice_mount:whereis_mount(<<"/local">>) =/= undefined end, true, 200),
        ice_test_helpers:await(fun() -> ice_stats:get({source, <<"/local">>}, <<"server_name">>) end,
                               <<"Upstream">>, 200),
        %% The relay's source is the upstream server.
        ?assertEqual(<<"127.0.0.1">>, ice_stats:get({source, <<"/local">>}, <<"source_ip">>)),
        ?assertEqual(1, ice_stats:get(source_relay_connections))
    end).

master_relay_test() ->
    Port = start_upstream([<<"/x">>, <<"/y">>]),
    Master = [{'master-server', "127.0.0.1"}, {'master-server-port', Port},
              {'master-update-interval', "1"}, {'master-username', "relay"}, {'master-password', "pw"}],
    ice_test_helpers:with_station([{'relay-password', "pw"} | Master], fun() ->
        ice_test_helpers:await(fun() -> ice_mount:whereis_mount(<<"/x">>) =/= undefined end, true, 200),
        ice_test_helpers:await(fun() -> ice_mount:whereis_mount(<<"/y">>) =/= undefined end, true, 200),
        ?assertEqual(<<"Upstream">>, ice_stats:get({source, <<"/x">>}, <<"server_name">>))
    end).

on_demand_relay_test() ->
    Port = start_upstream([<<"/r">>]),
    Relay = [{server, "127.0.0.1"}, {port, Port}, {mount, "/r"},
             {'local-mount', "/od"}, {'on-demand', "1"}],
    ice_test_helpers:with_station([{relay, Relay}], fun() ->
        timer:sleep(200),
        %% Nothing is pulled until a listener asks.
        ?assertEqual(undefined, ice_mount:whereis_mount(<<"/od">>)),
        {ok, L} = ice_test_helpers:connect(),
        ok = gen_tcp:send(L, "GET /od HTTP/1.1\r\n\r\n"),
        ?assertMatch({ok, <<"HTTP/1.0 200 OK", _/binary>>}, gen_tcp:recv(L, 0, 3000)),
        ?assertNotEqual(undefined, ice_mount:whereis_mount(<<"/od">>)),
        gen_tcp:close(L)
    end).

relay_credentials_test() ->
    %% A relay with username/password sends them to the upstream.
    Self = self(),
    {ok, Listen} = gen_tcp:listen(0, [binary, {packet, raw}, {active, false}, {reuseaddr, true}]),
    {ok, Port} = inet:port(Listen),
    spawn(fun() ->
        {ok, S} = gen_tcp:accept(Listen),
        {ok, Req} = gen_tcp:recv(S, 0, 2000),
        Self ! {req, Req},
        gen_tcp:send(S, "HTTP/1.0 200 OK\r\nContent-Type: audio/mpeg\r\n\r\n"),
        receive stop -> ok after 5000 -> ok end
    end),
    Relay = [{server, "127.0.0.1"}, {port, Port}, {mount, "/r"}, {username, "u"}, {password, "p"}],
    %% the station's defaults differ from the relay's own: the own ones win
    ice_test_helpers:with_station([{'relay-user', "feeder"}, {'relay-password', "pw"}, {relay, Relay}], fun() ->
        receive
            {req, Req} ->
                ?assertNotEqual(nomatch, binary:match(Req, <<"GET /r HTTP/1.0">>)),
                ?assertNotEqual(nomatch, binary:match(Req,
                    <<"Authorization: Basic ", (base64:encode("u:p"))/binary>>))
        after 3000 -> error(no_upstream_request)
        end
    end).

%% Icecast's <relay-user> and <relay-password> are the credentials a
%% relay uses when it names none of its own.
relay_user_default_test() ->
    Self = self(),
    {ok, Listen} = gen_tcp:listen(0, [binary, {packet, raw}, {active, false}, {reuseaddr, true}]),
    {ok, Port} = inet:port(Listen),
    spawn(fun() ->
        {ok, S} = gen_tcp:accept(Listen),
        {ok, Req} = gen_tcp:recv(S, 0, 2000),
        Self ! {req, Req},
        gen_tcp:send(S, "HTTP/1.0 200 OK\r\nContent-Type: audio/mpeg\r\n\r\n"),
        receive stop -> ok after 5000 -> ok end
    end),
    Relay = [{server, "127.0.0.1"}, {port, Port}, {mount, "/r"}, {'local-mount', "/l"}],
    ice_test_helpers:with_station([{'relay-user', "feeder"}, {'relay-password', "pw"},
                                   {relay, Relay}], fun() ->
        receive
            {req, Req} ->
                ?assertNotEqual(nomatch, binary:match(Req,
                    <<"Authorization: Basic ", (base64:encode("feeder:pw"))/binary>>))
        after 3000 -> error(no_upstream_request)
        end
    end).

%% A station's own server accepts its configured <relay-user> on the
%% relay's routes, so a relay pointing at a peer running this code
%% authenticates when <relay-user> is not the default.
server_accepts_configured_relay_user_test() ->
    ice_test_helpers:with_station([{'relay-user', "feeder"}, {'relay-password', "pw"}], fun() ->
        %% parsed headers carry lowercase keys, as the request parser makes them
        H = [{"authorization", <<"Basic ", (base64:encode("feeder:pw"))/binary>>}],
        ?assertEqual(ok, ice_admin:check_relay(H)),
        ?assertMatch({error, _}, ice_admin:check_relay([{"authorization", <<"Basic ", (base64:encode("relay:pw"))/binary>>}]))
    end).

%% A relay's username and password come from its own settings, else from
%% the station's <relay-user> and <relay-password>. With both of its own,
%% the config is never read. With a username and no password anywhere,
%% the password is "": a header built with an undefined password raised
%% inside the relay, the EXIT was swallowed, and the relay never retried.
relay_credentials_resolve_test() ->
    %% both its own: no config needed
    ?assertEqual({"own", "secret"}, ice_relay:credentials(#{username => "own", password => "secret"})),
    ice_test_helpers:with_station([{'relay-user', "feeder"}], fun() ->
        %% neither its own: the station's
        ?assertEqual({"feeder", "hackme"}, ice_relay:credentials(#{}))
    end),
    %% a station with a relay-user and no relay-password: the password
    %% is empty, never undefined. The harness always writes a relay
    %% password, so this config is written by hand.
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"),
                        "station-relay-nopass-" ++ os:getpid() ++ "-" ++ integer_to_list(erlang:unique_integer([positive, monotonic]))),
    ok = filelib:ensure_dir(filename:join(Dir, "x")),
    Config = filename:join(Dir, "icecast.xml"),
    ok = file:write_file(Config,
        "<icecast><hostname>x</hostname><authentication><relay-user>feeder</relay-user>"
        "<source-password>pw</source-password><admin-user>admin</admin-user>"
        "<admin-password>pw</admin-password></authentication>"
        "<listen-socket><port>0</port></listen-socket></icecast>"),
    {ok, _} = ice_config:load(Config),
    ?assertEqual({"feeder", ""}, ice_relay:credentials(#{username => "feeder"})),
    ?assertEqual({"feeder", ""}, ice_relay:credentials(#{})).

%% A relay's own credentials win over the station's defaults.
own_credentials_win_test() ->
    ice_test_helpers:with_station([{'relay-user', "feeder"}, {'relay-password', "pw"}], fun() ->
        ?assertEqual({"own", "secret"}, ice_relay:credentials(#{username => "own", password => "secret"})),
        ?assertEqual({"feeder", "pw"}, ice_relay:credentials(#{server => "127.0.0.1"}))
    end).

%% Through the wire: the relay's routes take the station's configured
%% <relay-user>, so a relay pointing at a peer running this code
%% authenticates when it is not the default "relay".
relay_route_wire_test() ->
    ice_test_helpers:with_station([{'relay-user', "feeder"}, {'relay-password', "pw"}], fun() ->
        {ok, List} = ice_test_helpers:request("GET /admin/streamlist.txt", [ice_test_helpers:basic("feeder", "pw")]),
        ?assertMatch(<<"HTTP/1.", _/binary>>, List),
        ?assertNotEqual(nomatch, binary:match(List, <<" 200 ">>)),
        {ok, Refused} = ice_test_helpers:request("GET /admin/streamlist.txt", [ice_test_helpers:basic("relay", "pw")]),
        ?assertNotEqual(nomatch, binary:match(Refused, <<" 401 ">>))
    end).

%% With a <relay-password> and no <relay-user>, the relay sends the
%% username "relay", which is what its peer's server expects by default.
default_username_is_relay_test() ->
    ice_test_helpers:with_station([], fun() ->
        %% the base config has a relay password and no relay-user
        ?assertEqual({"relay", "hackme"}, ice_relay:credentials(#{}))
    end).

%% A numeric-looking <username> or <password> arrives from the config as
%% an integer. The header must still be built: an integer raised inside
%% the relay, the EXIT was swallowed, and the relay never retried.
numeric_credentials_do_not_wedge_test() ->
    ?assertEqual({"12345", "67890"}, ice_relay:credentials(#{username => 12345, password => 67890})),
    ?assertEqual({"u", "p"}, ice_relay:credentials(#{username => <<"u">>, password => <<"p">>})).

%% A pull process that dies on a fault of its own must not wedge the
%% relay: the relay logs it and retries, as it does when the upstream
%% closes. Before, its EXIT fell through to the catch-all, pulling
%% stayed set, and the relay never pulled again.
puller_death_is_retried_test() ->
    Self = self(),
    {ok, Listen} = gen_tcp:listen(0, [binary, {packet, raw}, {active, false}, {reuseaddr, true}]),
    {ok, Port} = inet:port(Listen),
    %% an upstream that holds the connection open
    spawn(fun() ->
        {ok, S} = gen_tcp:accept(Listen),
        gen_tcp:recv(S, 0, 2000),
        Self ! accepted,
        receive stop -> ok after 8000 -> ok end,
        gen_tcp:close(S)
    end),
    Relay = [{server, "127.0.0.1"}, {port, Port}, {mount, "/r"}, {'local-mount', "/l"}],
    ice_test_helpers:with_station([{'relay-user', "feeder"}, {'relay-password', "pw"}, {relay, Relay}], fun() ->
        receive accepted -> ok after 3000 -> error(upstream_not_reached) end,
        [{_, Pid, _, _}] = supervisor:which_children(ice_relay_sup),
        %% the record's fields by position: puller is 12, pulling is 13
        Puller = element(12, sys:get_state(Pid)),
        ?assert(is_pid(Puller)),
        exit(Puller, kill),
        %% pulling is reset, and a retry is scheduled
        ice_test_helpers:await(fun() -> element(13, sys:get_state(Pid)) end, false, 200),
        ?assertEqual(undefined, element(12, sys:get_state(Pid))),
        Self ! stop
    end).

%% A relay that connects stays up: its state is the record, not a
%% reply tuple. connected/3 returned {noreply, State}, which the caller
%% wrapped again, so every successful relay crashed on its next message
%% and was restarted by the supervisor.
connected_relay_stays_up_test() ->
    Self = self(),
    {ok, Listen} = gen_tcp:listen(0, [binary, {packet, raw}, {active, false}, {reuseaddr, true}]),
    {ok, Port} = inet:port(Listen),
    spawn(fun() ->
        {ok, S} = gen_tcp:accept(Listen),
        gen_tcp:recv(S, 0, 2000),
        gen_tcp:send(S, "HTTP/1.0 200 OK\r\nContent-Type: audio/mpeg\r\n\r\n"),
        Self ! accepted,
        receive stop -> ok after 8000 -> ok end,
        gen_tcp:close(S)
    end),
    Relay = [{server, "127.0.0.1"}, {port, Port}, {mount, "/r"}, {'local-mount', "/l"}],
    ice_test_helpers:with_station([{'relay-user', "feeder"}, {'relay-password', "pw"}, {relay, Relay}], fun() ->
        receive accepted -> ok after 3000 -> error(upstream_not_reached) end,
        [{_, Pid, _, _}] = supervisor:which_children(ice_relay_sup),
        ice_test_helpers:await(fun() -> ice_mount:whereis_mount(<<"/l">>) =/= undefined end, true, 200),
        %% the state is the record itself: 12 fields, the first of which is the tag
        State = sys:get_state(Pid),
        ?assertEqual(13, tuple_size(State)),
        ?assertEqual(relay, element(1, State)),
        %% long enough for a restart to have happened, if it were going to
        timer:sleep(1500),
        ?assertEqual(Pid, element(2, hd(supervisor:which_children(ice_relay_sup)))),
        ?assertEqual(0, proplists:get_value(restarts, supervisor:count_children(ice_relay_sup), 0)),
        Self ! stop
    end).
