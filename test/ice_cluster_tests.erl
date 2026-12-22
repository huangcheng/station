%%% Two nodes in one VM: the origin runs the eunit process and a station;
%%% the peer is a station started with peer:start/1, connected back to the
%%% origin through <cluster>. One peer serves the whole module (a boot
%%% costs seconds); every test drives the real wire protocol on both nodes.
-module(ice_cluster_tests).

-include_lib("eunit/include/eunit.hrl").

-define(ORIGIN, 'station_test@localhost').
-define(PEER, "station_peer").

cluster_test_() ->
    {setup, fun start/0, fun stop/1,
     %% Each test gets its own 20 s timeout (a cross-node wait can exceed
     %% eunit's 5 s default) and runs independently: each boots its own
     %% origin station, so one hanging test cancels none of the others.
     [{timeout, 20, {"source on origin heard on peer", fun source_on_origin_heard_on_peer/0}},
      {timeout, 20, {"stats agree across nodes", fun stats_agree_across_nodes/0}},
      {timeout, 20, {"killsource on peer drops origin source", fun killsource_on_peer_drops_origin_source/0}},
      {timeout, 20, {"fallback on peer catches origin mount", fun fallback_on_peer_catches_origin_mount/0}},
      {timeout, 20, {"moveclients across nodes", fun moveclients_across_nodes/0}},
      {timeout, 20, {"same mount on two nodes refused", fun same_mount_on_two_nodes_refused/0}},
      {timeout, 20, {"listclients across nodes", fun listclients_across_nodes/0}},
      {timeout, 20, {"fallback when home node is lost", fun fallback_when_home_node_is_lost/0}}]}.

start() ->
    {ok, _} = net_kernel:start(?ORIGIN, #{name_domain => shortnames}),
    {Config, Root} = ice_test_helpers:write_peer_config(),
    {ok, Peer, Node} = peer:start(#{name => ?PEER, host => "localhost",
                                   args => ["-env", "ICE_CONFIG", Config] ++
                                            lists:append([["-pa", D] || D <- ice_test_helpers:code_path()])}),
    {ok, _} = ice_test_helpers:start_app_on(Node),
    #{peer => Peer, node => Node, config => Config, root => Root}.

stop(#{peer := Peer, root := Root}) ->
    peer:stop(Peer),
    net_kernel:stop(),
    file:del_dir_r(Root).

%%% Task 2

source_on_origin_heard_on_peer() ->
    ice_test_helpers:with_peer_config([], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{<<"name">> => <<"Cluster Show">>}),
        {ok, L, Head} = ice_test_helpers:peer_listen_head(<<"/live">>),
        ?assertNotEqual(nomatch, binary:match(Head, <<"icy-name: Cluster Show">>)),
        ok = ice_test_helpers:send_audio(<<"/live">>, <<"CLUSTER">>),
        ?assertEqual({ok, <<"CLUSTER">>}, gen_tcp:recv(L, 7, 5000))
    end).

same_mount_on_two_nodes_refused() ->
    ice_test_helpers:with_peer_config([], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        ?assertMatch({error, {source_rejected, <<"HTTP/1.0 403", _/binary>>}},
                     ice_test_helpers:peer_source(<<"/live">>, #{}))
    end).

%%% Task 3

stats_agree_across_nodes() ->
    ice_test_helpers:with_peer_config([], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{<<"name">> => <<"Stats">>}),
        {ok, _} = ice_test_helpers:peer_listen(<<"/live">>),
        ?assertEqual(ok, ice_test_helpers:await(
                            fun() -> xml_tag(ice_test_helpers:peer_request("GET /admin/stats", [basic("admin", "hackme")]),
                                             <<"listeners">>) end, <<"1">>, 100)),
        ?assertNotEqual(nomatch, binary:match(element(2, ice_test_helpers:request("GET /admin/stats", [basic("admin", "hackme")])),
                                              <<"<source mount=\"/live\">">>)),
        ?assertEqual(xml_tag(ice_test_helpers:peer_request("GET /status-json.xsl", []), <<"listeners">>),
                     xml_tag(ice_test_helpers:request("GET /status-json.xsl", []), <<"listeners">>))
    end).

%%% Task 4

fallback_on_peer_catches_origin_mount() ->
    ice_test_helpers:with_peer_config([], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, _} = ice_test_helpers:peer_source(<<"/fb">>, #{}),
        {ok, L} = ice_test_helpers:peer_listen(<<"/live">>),
        {ok, _} = gen_tcp:recv(L, 0, 5000),
        gen_tcp:close(S),
        ok = ice_test_helpers:send_peer_audio(<<"/fb">>, <<"PEERFB">>),
        ?assertEqual({ok, <<"PEERFB">>}, gen_tcp:recv(L, 6, 5000))
    end).

fallback_when_home_node_is_lost() ->
    ice_test_helpers:with_peer_config([], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, _} = ice_test_helpers:peer_source(<<"/fb">>, #{}),
        {ok, L} = ice_test_helpers:peer_listen(<<"/live">>),
        {ok, _} = gen_tcp:recv(L, 0, 5000),
        ok = erpc:call(ice_test_helpers:peer_node(), erlang, disconnect_node, [node()]),
        ok = ice_test_helpers:send_peer_audio(<<"/fb">>, <<"PEERFB">>),
        ?assertEqual({ok, <<"PEERFB">>}, gen_tcp:recv(L, 6, 8000)),
        ice_test_helpers:await(fun() -> lists:member(ice_test_helpers:peer_node(), nodes()) end, true, 400)
    end).

%%% Task 5

killsource_on_peer_drops_origin_source() ->
    ice_test_helpers:with_peer_config([], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, _} = ice_test_helpers:peer_request("GET /admin/killsource?mount=/live", [basic("admin", "hackme")]),
        ?assertEqual({error, closed}, gen_tcp:recv(S, 0, 5000))
    end).

moveclients_across_nodes() ->
    ice_test_helpers:with_peer_config([], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, _} = ice_test_helpers:peer_source(<<"/dst">>, #{}),
        {ok, L} = ice_test_helpers:peer_listen(<<"/live">>),
        {ok, _} = gen_tcp:recv(L, 0, 5000),
        {ok, _} = ice_test_helpers:request("GET /admin/moveclients?mount=/live&destination=/dst", [basic("admin", "hackme")]),
        ok = ice_test_helpers:send_peer_audio(<<"/dst">>, <<"MOVED">>),
        ?assertEqual({ok, <<"MOVED">>}, gen_tcp:recv(L, 5, 5000))
    end).

listclients_across_nodes() ->
    ice_test_helpers:with_peer_config([], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, L} = ice_test_helpers:peer_listen(<<"/live">>),
        Found = ice_test_helpers:await(
                  fun() -> has_listeners_row(ice_test_helpers:request("GET /admin/listclients?mount=/live",
                                                                      [basic("admin", "hackme")])) end,
                  true, 100),
        ?assertEqual(true, Found),
        {ok, _} = ice_test_helpers:request("GET /admin/killclient?mount=/live&id=1", [basic("admin", "hackme")]),
        ?assertEqual({error, closed}, gen_tcp:recv(L, 0, 5000))
    end).

%%% Helpers

basic(User, Pass) ->
    ice_test_helpers:basic(User, Pass).

has_listeners_row({ok, Body}) -> binary:match(Body, <<"<Listeners>1</Listeners>">>) =/= nomatch;
has_listeners_row(_) -> false.

%% The per-source <Tag> text in an /admin/stats body (inside the
%% <source> element, not the server-wide counter of the same name), or
%% the first "tag": value in a JSON body.
xml_tag({ok, Body}, Tag) ->
    case binary:split(Body, <<"<source">>) of
        [_Global, Source] ->
            Pattern = <<"<", Tag/binary, ">">>,
            case binary:match(Source, Pattern) of
                nomatch -> undefined;
                {Pos, Len} -> value(binary:part(Source, Pos + Len, 32))
            end;
        [_Json] ->
            J = <<"\"", Tag/binary, "\":">>,
            case binary:match(Body, J) of
                nomatch -> undefined;
                {Pos, Len} -> value(binary:part(Body, Pos + Len, 32))
            end
    end;
xml_tag(_, _) -> undefined.

value(Bin) ->
    hd(binary:split(Bin, [<<"<">>, <<",">>, <<"}">>], [global])).
