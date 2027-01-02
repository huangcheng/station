%%%-------------------------------------------------------------------
%% @doc Cluster membership, per node. Connects the peers named in
%% <cluster> and keeps them connected, and joins a pg scope so every
%% node finds the others' ice_cluster pid with a local read. Peers send
%% their mount announcements and stats to this process, which forwards
%% them to the local registry and stats; it is the one address a peer
%% needs. A node without <cluster> connects to nothing and this process
%% is never on any path.
%% @end
%%%-------------------------------------------------------------------
-module(ice_cluster).

-behaviour(gen_server).

-export([start_link/0, peers/0, notify/1, mounts/0, configured_nodes/0, set_nodes/1]).
-export([set_removed/2, sync_removed/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(SERVER, ?MODULE).
%% The pg scope's name must differ from this process's registered name:
%% pg registers the scope locally too, and the two would collide.
-define(SCOPE, ice_cluster_scope).
-define(GROUP, nodes).
-define(RETRY_MS, 5000).
%% How long to wait for pg to converge after nodeup before asking a peer.
-define(PG_WAIT_MS, 200).
-define(ASK_TRIES, 25).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?SERVER}, ?MODULE, [], []).

%% The ice_cluster pids of every connected peer. A local pg read.
%% Callers are usually other processes (a mount announcing itself), so
%% this node's own ice_cluster is removed by name, not by self().
-spec peers() -> [pid()].
peers() ->
    case ets:info(?SCOPE) of
        undefined -> [];
        _ -> lists:delete(erlang:whereis(?SERVER), pg:get_members(?SCOPE, ?GROUP))
    end.

-define(NODES, ice_cluster_nodes).

%% The peers this node connects to, from its <cluster> element. Named
%% configured_nodes/0, not nodes/0: the BIF nodes/0 is the connected
%% nodes, and a local nodes/0 would shadow it and read as the same thing.
-spec configured_nodes() -> [string()].
configured_nodes() ->
    case ets:info(?NODES) of
        undefined -> [];
        _ -> lists:sort([N || {N} <- ets:tab2list(?NODES),
                             ice_peer_policy:allowed(unicode:characters_to_binary(N))])
    end.

-spec set_nodes([string()]) -> ok.
set_nodes(Names) ->
    case ets:info(?NODES) of
        undefined ->
            ets:new(?NODES, [named_table, public, set, {read_concurrency, true}, {heir, heir(), none}]);
        _ ->
            ets:delete_all_objects(?NODES)
    end,
    ets:insert(?NODES, [{N} || N <- Names]),
    ok.

%% Every mount this node knows about, local and remote.
-spec mounts() -> [{binary(), pid()}].
mounts() ->
    ice_mount_registry:local_mounts() ++ ice_cluster_registry:remote_mounts().

%% ------------------------------------------------------------------

-spec set_removed(binary(), boolean()) -> ok | {error, term()}.
set_removed(Name, Remove) ->
    gen_server:call(?SERVER, {set_removed, Name, Remove}).

-spec sync_removed(term()) -> ok | {error, term()}.
sync_removed(Names) ->
    gen_server:call(?SERVER, {sync_removed, Names}).

init([]) ->
    ok = ice_peer_policy:load(),
    %% This node's <cluster> peers, as parse_cluster/1 stored them.
    Nodes = case ets:info(?NODES) of
                undefined -> [];
                _ -> [N || {N} <- ets:tab2list(?NODES)]
            end,
    %% The registry that holds peer mounts and their settings is this
    %% process's child so it lives exactly as long.
    {ok, _} = ice_cluster_registry:start_link(),
    %% The scope is linked here so it lives exactly as long as this
    %% process; a scope started by a transient caller never converges.
    {ok, _} = pg:start_link(?SCOPE),
    ok = pg:join(?SCOPE, ?GROUP, self()),
    %% Watch the group: when a peer's ice_cluster joins (a station that
    %% started before us, or one that restarted), announcements between
    %% us may have been lost. The joiner and the existing members then
    %% exchange mounts, so neither side can be left out of date.
    {_PgRef, Existing} = pg:monitor(?SCOPE, ?GROUP),
    ok = net_kernel:monitor_nodes(true),
    [reject_peer(N) || N <- nodes(), not ice_peer_policy:allowed(N)],
    case ice_edge:connected() of
        true -> [exchange(P) || P <- lists:delete(self(), Existing), ice_peer_policy:allowed(node(P))];
        false -> [erlang:disconnect_node(N) || N <- nodes()]
    end,
    ok = ice_hooks:register(ice_cluster_hooks,
                            [mount_up, mount_down, whereis_mount, mount_settings,
                             listener_bump, mount_lost, stats_changed]),
    self() ! connect,
    {ok, #{nodes => Nodes}}.

handle_call({set_removed, Name, Remove}, _, S) ->
    apply_policy(ice_peer_policy:update(Name, Remove), S);
handle_call({sync_removed, Names}, _, S) ->
    apply_policy(ice_peer_policy:sync(Names), S);
handle_call(_Request, _From, S) ->
    {reply, ok, S}.

apply_policy(ok, S) ->
    [reject_peer(N) || N <- nodes(), not ice_peer_policy:allowed(N)],
    {reply, ok, S};
apply_policy(Error, S) ->
    {reply, Error, S}.

%% A peer with a live grant can retry while the previous distribution
%% connection is closing. Recheck after nodeup and pg have converged.
%% Always consult the latest policy so reapproval cancels a pending cut.
reject_peer(Node) ->
    erlang:disconnect_node(Node),
    erlang:send_after(250, self(), {verify_disconnect, Node}).

handle_cast(_Msg, S) ->
    {noreply, S}.

handle_info({verify_disconnect, Node}, S) ->
    case lists:member(Node, nodes()) andalso
         (not ice_edge:connected() orelse not ice_peer_policy:allowed(Node)) of
        true -> reject_peer(Node);
        false -> ok
    end,
    {noreply, S};
handle_info(Msg, S) ->
    case ice_edge:connected() of
        true -> dispatch(Msg, S);
        false ->
            case Msg of
                {nodeup, Peer} -> reject_peer(Peer);
                _ -> ok
            end,
            {noreply, S}
    end.

dispatch({nodeup, Node}, S) ->
    case ice_peer_policy:allowed(Node) of
        true -> joined(Node, S);
        false -> reject_peer(Node), {noreply, S}
    end;
dispatch(connect, S) ->
    {noreply, connect_missing(S)};
%% A peer's ice_cluster joined the group (or left): exchange mounts so a
%% lost announcement is repaired from either side.
dispatch({_PgRef, join, _Group, Pids}, S) ->
    [case ice_peer_policy:allowed(node(P)) of
         true -> exchange(P);
         false -> reject_peer(node(P))
     end || P <- Pids, P =/= self()],
    {noreply, S};
dispatch({_PgRef, leave, _Group, _Pids}, S) ->
    {noreply, S};
dispatch({ask_mounts, Node, Tries}, S) ->
    ice_peer_policy:allowed(Node) andalso ask_mounts(Node, Tries),
    {noreply, S};
dispatch({retry, Name}, S) ->
    case lists:member(Name, [node() | erlang:nodes()]) orelse
         not lists:member(atom_to_list(Name), configured_nodes()) of
        false ->
            case net_kernel:connect_node(Name) of
                true -> ok;
                _ -> erlang:send_after(?RETRY_MS, self(), {retry, Name})
            end;
        true -> ok
    end,
    {noreply, S};
%% A peer asks for this node's mounts (it just connected): answer it
%% directly, as if each mount had just announced itself to that peer, and
%% ask each mount to publish its counters so the asker has numbers too.
dispatch({mounts_request, From}, S) ->
    %% Any connected node may ask, not only a configured peer: the
    %% cluster is a mesh, and a node may reach this one through another.
    case ice_peer_policy:allowed(node(From)) andalso lists:member(node(From), erlang:nodes()) of
        true ->
            [From ! {mount_up, N, P, Props, Settings}
             || {N, P} <- mounts(), node(P) =:= node(),
                Props <- [ice_stats:get_source(N)], is_map(Props),
                Settings <- [mount_settings(P)]],
            [ice_hooks:stats_changed(N, [listeners]) || {N, P} <- mounts(), node(P) =:= node()];
        false ->
            ok
    end,
    {noreply, S};
%% Peers send their mount announcements here; the registry is the owner.
dispatch({mount_up, _, Pid, _, _} = Msg, S) ->
    ice_peer_policy:allowed(node(Pid)) andalso gen_server:cast(ice_cluster_registry, Msg),
    {noreply, S};
dispatch({mount_down, _, _} = Msg, S) ->
    gen_server:cast(ice_cluster_registry, Msg),
    {noreply, S};
dispatch({stats_publish, Mount, Counters, Props}, S) ->
    ice_stats:apply_source(Mount, Counters, Props),
    {noreply, S};
dispatch({nodedown, Node}, S) ->
    case lists:member(atom_to_list(Node), configured_nodes()) of
        true ->
            ice_log:info("cluster: node down ~s; reconnecting every ~B s", [Node, ?RETRY_MS div 1000]),
            erlang:send_after(?RETRY_MS, self(), {retry, Node});
        false ->
            ok
    end,
    {noreply, S};
dispatch(_Info, S) ->
    {noreply, S}.

%% monitor_nodes/1 delivers 2-tuples; the 3-tuple form needs the
%% node_type option, which is not used here.
joined(Node, S) ->
    ice_log:info("cluster: node up ~s", [Node]),
    %% This node did not see the peer's mounts come up: ask it for them.
    %% Asking is the late joiner's job, because nodeup arrives before pg
    %% has converged and the peer's ice_cluster pid may not be in peers().
    ask_mounts(Node, ?ASK_TRIES),
    [ice_hooks:stats_changed(N, [listeners]) || {N, P} <- mounts(), node(P) =:= node()],
    {noreply, S}.

terminate(_Reason, _S) ->
    ok.

code_change(_OldVsn, S, _Extra) ->
    {ok, S}.

%% Ask a peer that just came up for its mounts. Its ice_cluster pid
%% arrives with pg a moment later, so this waits for it rather than
%% racing: try now, and again on a short timer if pg has not converged.
ask_mounts(Node, Tries) ->
    case [P || P <- peers(), node(P) =:= Node] of
        [Peer | _] ->
            Peer ! {mounts_request, self()},
            ok;
        [] when Tries > 1 ->
            erlang:send_after(?PG_WAIT_MS, self(), {ask_mounts, Node, Tries - 1}),
            ok;
        [] ->
            %% The peer is gone again, or never joined pg; if it returns
            %% it will connect and ask, and its mounts announce themselves.
            ice_log:warning("cluster: ~s came up but never joined the scope", [Node]),
            ok
    end.

%% Tell every peer about something, by node name rather than by pg member.
%% A peer is connected before its ice_cluster has joined the pg scope, and
%% an announcement sent only to the scope's members was lost for good: the
%% name is registered on the peer as soon as its ice_cluster starts, so a
%% send to {ice_cluster, Node} reaches it in that window too.
-spec notify(term()) -> ok.
notify(Msg) ->
    Nodes = lists:usort([node(P) || P <- peers()] ++ erlang:nodes()),
    [erlang:send({?SERVER, N}, Msg) || N <- Nodes, N =/= node(), ice_peer_policy:allowed(N)],
    ok.

%% A local mount's portable settings; the mount answers, and a mount that
%% dies in between is simply not replayed.
mount_settings(P) ->
    try gen_server:call(P, settings, 1000)
    catch exit:_ -> #{} end.

%% Connect every configured peer that is not already connected; the
%% ones that refuse are retried by the nodedown path on their timer.
connect_missing(S) ->
    Missing = [N || Name <- configured_nodes(),
                    begin
                        N = list_to_atom(Name),
                        not lists:member(N, [node() | erlang:nodes()])
                    end],
    %% connect_node answers true | false | ignored (ignored when this
    %% node is not distributed); only true means connected.
    [case net_kernel:connect_node(N) of
         true -> ask_mounts(N, ?ASK_TRIES);
         _ -> erlang:send_after(?RETRY_MS, self(), {retry, N})
     end || N <- Missing],
    %% A peer that was already connected when this node started (the
    %% peer connected first, or peer:start connected it) never yields a
    %% nodeup, so ask every configured peer that is up now.
    [ask_mounts(N, ?ASK_TRIES) || N <- configured_up()],
    S.

%% Configured peers that are connected right now.
configured_up() ->
    [N || Name <- configured_nodes(),
          begin
              N = list_to_atom(Name),
              lists:member(N, erlang:nodes())
          end].

%% The registered table heir; this process if it is not running yet.
heir() ->
    case ice_hooks:table_heir() of undefined -> self(); H -> H end.

%% Exchange mount lists with a peer: send ours (so it learns what it
%% missed) and ask for its (so we learn what we missed).
exchange(Peer) ->
    MyPid = self(),
    [Peer ! {mount_up, N, P, Props, Settings}
     || {N, P} <- mounts(), node(P) =:= node(),
        {ok, Props} <- [ice_stats:get_source(N)], Props =/= undefined,
        Settings <- [mount_settings(P)]],
    Peer ! {mounts_request, MyPid},
    ok.
