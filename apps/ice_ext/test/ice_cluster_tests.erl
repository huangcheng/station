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
      {timeout, 20, {"fallback when home node is lost", fun fallback_when_home_node_is_lost/0}},
      {timeout, 20, {"home-only fallback followed across nodes", fun home_only_fallback_followed_across_nodes/0}},
      %% Boots a third OS process, which can take well over 10 s on a
      %% loaded machine; the test itself needs seconds after that.
      {timeout, 60, {"late-joining peer gets the mount replay", fun late_joining_peer_gets_mount_replay/0}},
      {timeout, 20, {"a default block does not mask replicated settings", fun default_block_does_not_mask_replicated_settings/0}},
      {timeout, 20, {"remote home with no fallback lets the listener try its own",
                     fun remote_home_with_no_fallback_lets_listener_try_its_own/0}},
      {timeout, 20, {"replicated settings expire after the grace period",
                     fun replicated_settings_expire_after_grace/0}},
      {timeout, 60, {"a mount announced before the peer joins the scope still reaches it",
                     fun mount_announced_reaches_a_connected_node_outside_the_scope/0}}]}.

start() ->
    %% Start distribution only if it is not already up, and never stop it
    %% here: net_kernel:stop/0 takes it down for every test in the VM, so
    %% another test that was using distribution failed with nodistribution.
    ok = ice_test_helpers:ensure_distribution(),
    {Config, Root} = ice_test_helpers:write_peer_config(),
    {ok, Peer, Node} = peer:start(#{name => ?PEER, host => "localhost",
                                   args => ["-env", "ICE_CONFIG", Config] ++
                                            lists:append([["-pa", D] || D <- ice_test_helpers:code_path()])}),
    {ok, _} = ice_test_helpers:start_app_on(Node),
    #{peer => Peer, node => Node, config => Config, root => Root}.

stop(#{peer := Peer, root := Root}) ->
    %% A test that disconnected the distribution can leave peer:stop unable
    %% to finish; it must not take the whole module's cleanup with it.
    try peer:stop(Peer) catch _:_ -> ok end,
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
        %% The peer refuses the name once it has learned the mount; the
        %% announcement is a message, so wait for it before trying.
        ok = ice_test_helpers:await(
               fun() -> erpc:call(ice_test_helpers:peer_node(), ice_mount_registry, whereis, [<<"/live">>]) end,
               ice_mount:whereis_mount(<<"/live">>), 400),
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
    %% The mount block applies on the node the source connects to, so
    %% /live's fallback is configured on the origin; /fb itself is live
    %% on the peer, and the chain resolves there through the registry.
    LiveFallback = [{mount, [{'mount-name', "/live"}, {'fallback-mount', "/fb"}]}],
    ice_test_helpers:with_peer_config(LiveFallback, fun() ->
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, _} = ice_test_helpers:peer_source(<<"/fb">>, #{}),
        {ok, L} = ice_test_helpers:peer_listen(<<"/live">>),
        gen_tcp:close(S),
        ok = ice_test_helpers:send_peer_audio(<<"/fb">>, <<"PEERFB">>),
        ?assertEqual({ok, <<"PEERFB">>}, gen_tcp:recv(L, 6, 5000))
    end).

fallback_when_home_node_is_lost() ->
    %% When the home node dies its mount_fallback message never arrives,
    %% so a listener on another node must follow its own node's chain on
    %% the mount monitor's DOWN. The home node's config is unreachable
    %% then, so /live -> /fb is configured on the peer and /fb is live
    %% on the peer. The origin's mount is killed the way a crash kills
    %% it (exit/1, not a stop that would deliver terminate's message).
    ice_test_helpers:with_peer_config([], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, _} = ice_test_helpers:peer_source(<<"/fb">>, #{}),
        {ok, L} = ice_test_helpers:peer_listen(<<"/live">>),
        MP = ice_mount:whereis_mount(<<"/live">>),
        exit(MP, kill),
        ok = ice_test_helpers:send_peer_audio(<<"/fb">>, <<"PEERFB">>),
        ?assertEqual({ok, <<"PEERFB">>}, gen_tcp:recv(L, 6, 8000))
    end).

%%% Home-node-only fallback: the <mount> block lives on the node the
%%% source connected to; a listener on another node must still follow it
%%% when that node is lost. This is the configuration the earlier tests
%%% did not exercise: the peer's config has NO /live block.
home_only_fallback_followed_across_nodes() ->
    %% The fixture's peer config carries /live -> /fb for the older tests;
    %% this test needs a peer WITHOUT it, so it uses a different mount.
    HomeFallback = [{mount, [{'mount-name', "/home"}, {'fallback-mount', "/fb"}]}],
    ice_test_helpers:with_peer_config(HomeFallback, fun() ->
        {ok, _} = ice_test_helpers:source(<<"/home">>, #{}),
        {ok, _} = ice_test_helpers:peer_source(<<"/fb">>, #{}),
        {ok, L} = ice_test_helpers:peer_listen(<<"/home">>),
        MP = ice_mount:whereis_mount(<<"/home">>),
        exit(MP, kill),
        ok = ice_test_helpers:send_peer_audio(<<"/fb">>, <<"PEERFB">>),
        ?assertEqual({ok, <<"PEERFB">>}, gen_tcp:recv(L, 6, 8000))
    end).

%%% A peer that connects after the source is already up must still learn
%%% the mount (the nodeup replay). The fixture's peer is up before any
%%% test, so this exercises the replay directly: disconnect the peer from
%%% the distribution, let it reconnect, and check it still resolves.
late_joining_peer_gets_mount_replay() ->
    %% A third node boots after /live is already up on the origin: it
    %% never saw the announcement, so the nodeup replay must tell it.
    %% (A deliberate disconnect_node is sticky in Erlang and the wrong
    %% primitive for this; a node that arrives late is the real case.)
    ice_test_helpers:with_peer_config([], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        Late = ice_test_helpers:start_late_peer(),
        try
            ?assertEqual(ok, ice_test_helpers:await(
                                 fun() -> erpc:call(Late, ice_mount_registry, whereis, [<<"/live">>]) end,
                                 ice_mount:whereis_mount(<<"/live">>), 400)),
            %% and it is a full member: a listener there hears the origin.
            {ok, L, _} = ice_test_helpers:listen_on_node(Late, <<"/live">>),
            ok = ice_test_helpers:send_audio(<<"/live">>, <<"LATE">>),
            ?assertEqual({ok, <<"LATE">>}, gen_tcp:recv(L, 4, 5000))
        after
            ice_test_helpers:stop_late_peer(Late)
        end
    end).

%%% A local type="default" mount block answers every mount name, so it
%%% must not mask the settings a mount carried here from its home node.
default_block_does_not_mask_replicated_settings() ->
    ice_test_helpers:with_station([{mount, [{type, "default"}, {mp3_metadata_interval, "8192"}]}], fun() ->
        ets:insert(ice_mount_settings, {<<"/remote">>, #{fallback_mount => "/fb"}}),
        ?assertEqual({ok, #{fallback_mount => "/fb"}}, ice_hooks:mount_settings(<<"/remote">>, ice_config:mount(<<"/remote">>))),
        %% A mount with no replicated settings still gets the default block.
        ?assertMatch({ok, #{mp3_metadata_interval := "8192"}}, ice_hooks:mount_settings(<<"/other">>, ice_config:mount(<<"/other">>)))
    end).

%%% The home node resolves its own fallback chain, and may report none
%%% (it has no block for the mount). A listener on another node must still
%%% try its own node's chain rather than closing on the message.
remote_home_with_no_fallback_lets_listener_try_its_own() ->
    ice_test_helpers:with_station([{cluster, [{node, "station_peer@localhost"}]}], fun() ->
        %% Origin (the source's home) has NO /live block; the peer has one.
        %% A normal source disconnect makes the home node's mount resolve
        %% its own chain to none and send {mount_fallback, /live, none};
        %% the listener on the peer must still try its own chain.
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, _} = ice_test_helpers:peer_source(<<"/fb">>, #{}),
        {ok, L} = ice_test_helpers:peer_listen(<<"/live">>),
        gen_tcp:close(S),
        ok = ice_test_helpers:send_peer_audio(<<"/fb">>, <<"PEERFB">>),
        ?assertEqual({ok, <<"PEERFB">>}, gen_tcp:recv(L, 6, 8000))
    end).

%%% A mount's settings outlive its pid only for a grace period; after
%%% that they are dropped, so a mount gone from every node does not keep
%%% its row forever. Uses a mount name the peer has no block for, so
%%% settings/1 can only be the replicated one.
replicated_settings_expire_after_grace() ->
    %% The grace env is read on the node whose registry owns the row.
    Late = ice_test_helpers:peer_node(),
    _ = erpc:call(Late, application, set_env, [ice_ext, settings_grace_ms, 300]),
    try
        ice_test_helpers:with_peer_config(
          [{mount, [{'mount-name', "/home"}, {'fallback-mount', "/fb"}]}], fun() ->
            {ok, S} = ice_test_helpers:source(<<"/home">>, #{}),
            ok = ice_test_helpers:await(
                   fun() -> erpc:call(ice_test_helpers:peer_node(), ice_hooks, mount_settings, [<<"/home">>, default]) end,
                   {ok, #{fallback_mount => "/fb"}}, 100),
            %% A clean stop retracts the mount: the peer drops the pid but
            %% keeps the settings for the grace period.
            gen_tcp:close(S),
            ok = ice_test_helpers:await(
                   fun() -> erpc:call(ice_test_helpers:peer_node(), ice_mount_registry, whereis, [<<"/home">>]) end,
                   undefined, 100),
            ?assertMatch({ok, #{fallback_mount := "/fb"}},
                         erpc:call(ice_test_helpers:peer_node(), ice_hooks, mount_settings, [<<"/home">>, default])),
            %% After the grace period the row is gone.
            ok = ice_test_helpers:await(
                   fun() -> erpc:call(ice_test_helpers:peer_node(), ice_hooks, mount_settings, [<<"/home">>, default]) end,
                   default, 100)
        end)
    after
        erpc:call(Late, application, unset_env, [ice_ext, settings_grace_ms])
    end.

%%% Task 5%%% Task 5%%% Task 5

killsource_on_peer_drops_origin_source() ->
    ice_test_helpers:with_peer_config([], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        %% The peer acts on the mount once it has learned of it; the
        %% announcement is a message. Without this the admin call can
        %% answer "Mount does not exist" and the test would only time out.
        ok = ice_test_helpers:await(
               fun() -> erpc:call(ice_test_helpers:peer_node(), ice_mount_registry, whereis, [<<"/live">>]) end,
               ice_mount:whereis_mount(<<"/live">>), 400),
        {ok, Reply} = ice_test_helpers:peer_request("GET /admin/killsource?mount=/live", [basic("admin", "hackme")]),
        ?assertNotEqual(nomatch, binary:match(Reply, <<"<return>1</return>">>)),
        ?assertEqual({error, closed}, gen_tcp:recv(S, 0, 5000))
    end).

moveclients_across_nodes() ->
    ice_test_helpers:with_peer_config([], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, _} = ice_test_helpers:peer_source(<<"/dst">>, #{}),
        {ok, L} = ice_test_helpers:peer_listen(<<"/live">>),
        {ok, _} = ice_test_helpers:request("GET /admin/moveclients?mount=/live&destination=/dst", [basic("admin", "hackme")]),
        ok = ice_test_helpers:send_peer_audio(<<"/dst">>, <<"MOVED">>),
        ?assertEqual({ok, <<"MOVED">>}, gen_tcp:recv(L, 5, 5000))
    end).

listclients_across_nodes() ->
    ice_test_helpers:with_peer_config([], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, L, _Head} = ice_test_helpers:peer_listen_head(<<"/live">>, <<"cluster-listener/1">>),
        Resp = fun() -> ice_test_helpers:request("GET /admin/listclients?mount=/live",
                                                 [basic("admin", "hackme")]) end,
        ok = ice_test_helpers:await(fun() -> has_listeners_row(Resp()) end, true, 100),
        {ok, Body} = Resp(),
        %% The docs' listclients shows each listener's own IP and user
        %% agent, which for a cluster live on the listener's node.
        ?assertNotEqual(nomatch, binary:match(Body, <<"<UserAgent>cluster-listener/1</UserAgent>">>)),
        ?assertEqual(nomatch, binary:match(Body, <<"<UserAgent>Unknown</UserAgent>">>)),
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

%%% A peer can be connected before its ice_cluster joins the pg scope: a
%%% mount announced in that window was sent to the scope's members alone,
%%% which did not include it, and lost for good. The announcement goes to
%%% every connected node's ice_cluster by name now. A connected node with a
%%% registered ice_cluster and no place in the scope stands in for the
%%% window: a mount announced here must reach it.
mount_announced_reaches_a_connected_node_outside_the_scope() ->
    %% Inside the fixture, so the origin has a live scope whose members
    %% include the fixture peer; the probe node is genuinely outside it.
    ice_test_helpers:with_peer_config([], fun() ->
        Self = self(),
        {ok, _Peer, Node} = peer:start(#{name => "zz_notify_probe", host => "localhost",
                                         args => lists:append([["-pa", D] || D <- ice_test_helpers:code_path()])}),
        try
            Holder = spawn(Node, ice_test_helpers, notify_probe, [Self]),
            true = rpc:call(Node, erlang, register, [ice_cluster, Holder]),
            %% the scope is live, and its members do not include the probe
            ?assertNotEqual([], ice_cluster:peers()),
            ?assertNot(lists:member(Node, [node(P) || P <- ice_cluster:peers()])),
            ok = ice_cluster_hooks:mount_up(<<"/live">>, self(), #{}, #{}),
            receive
                {probe_got, {mount_up, <<"/live">>, _, _, _}} -> ok
            after 10000 -> error(mount_announced_did_not_reach_a_connected_node_outside_the_scope)
            end
        after
            catch peer:stop(Node)
        end
    end).
