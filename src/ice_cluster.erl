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

-export([start_link/0, peers/0, mounts/0]).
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

%% Every mount this node knows about, local and remote.
-spec mounts() -> [{binary(), pid()}].
mounts() ->
    Local = case ets:info(ice_mount_registry) of
                undefined -> [];
                _ -> ets:tab2list(ice_mount_registry)
            end,
    Local ++ ice_mount_registry:remote_mounts().

%% ------------------------------------------------------------------

init([]) ->
    %% The scope is linked here so it lives exactly as long as this
    %% process; a scope started by a transient caller never converges.
    {ok, _} = pg:start_link(?SCOPE),
    ok = pg:join(?SCOPE, ?GROUP, self()),
    ok = net_kernel:monitor_nodes(true),
    self() ! connect,
    {ok, #{}}.

handle_call(_Request, _From, S) ->
    {reply, ok, S}.

handle_cast(_Msg, S) ->
    {noreply, S}.

handle_info(connect, S) ->
    {noreply, connect_missing(S)};
handle_info({ask_mounts, Node, Tries}, S) ->
    ask_mounts(Node, Tries),
    {noreply, S};
handle_info({retry, Name}, S) ->
    case lists:member(Name, [node() | nodes()]) of
        false ->
            case net_kernel:connect_node(Name) of
                true -> ok;
                _ -> erlang:send_after(?RETRY_MS, self(), {retry, Name})
            end;
        true -> ok
    end,
    {noreply, S};
%% monitor_nodes/1 delivers 2-tuples; the 3-tuple form needs the
%% node_type option, which is not used here.
handle_info({nodeup, Node}, S) ->
    ice_log:info("cluster: node up ~s", [Node]),
    %% This node did not see the peer's mounts come up: ask it for them.
    %% Asking is the late joiner's job, because nodeup arrives before pg
    %% has converged and the peer's ice_cluster pid may not be in peers().
    ask_mounts(Node, ?ASK_TRIES),
    [gen_server:cast(P, publish) || {_, P} <- mounts(), node(P) =:= node()],
    {noreply, S};
%% A peer asks for this node's mounts (it just connected): answer it
%% directly, as if each mount had just announced itself to that peer.
handle_info({mounts_request, From}, S) ->
    case lists:member(node(From), nodes()) of
        true ->
            [From ! {mount_up, N, P, Props, Settings}
             || {N, P} <- mounts(), node(P) =:= node(),
                Props <- [ice_stats:get_source(N)], is_map(Props),
                Settings <- [mount_settings(P)]];
        false ->
            ok
    end,
    {noreply, S};
handle_info({publish_request, From}, S) ->
    case lists:member(node(From), nodes()) of
        true -> [gen_server:cast(P, publish) || {_, P} <- mounts(), node(P) =:= node()];
        false -> ok
    end,
    {noreply, S};
%% Peers send their mount announcements here; the registry is the owner.
handle_info({mount_up, _, _, _, _} = Msg, S) ->
    gen_server:cast(ice_mount_registry, Msg),
    {noreply, S};
handle_info({mount_down, _, _} = Msg, S) ->
    gen_server:cast(ice_mount_registry, Msg),
    {noreply, S};
handle_info({stats_publish, Mount, Counters, Props}, S) ->
    ice_stats:publish_apply(Mount, Counters, Props),
    {noreply, S};
handle_info({nodedown, Node}, S) ->
    case lists:member(atom_to_list(Node), ice_config:get(cluster)) of
        true ->
            ice_log:info("cluster: node down ~s; reconnecting every ~B s", [Node, ?RETRY_MS div 1000]),
            erlang:send_after(?RETRY_MS, self(), {retry, Node});
        false ->
            ok
    end,
    {noreply, S};
handle_info(_Info, S) ->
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
            Peer ! {publish_request, self()},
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

%% A local mount's portable settings; the mount answers, and a mount that
%% dies in between is simply not replayed.
mount_settings(P) ->
    try gen_server:call(P, settings, 1000)
    catch exit:_ -> #{} end.

%% Connect every configured peer that is not already connected; the
%% ones that refuse are retried by the nodedown path on their timer.
connect_missing(S) ->
    Missing = [N || Name <- ice_config:get(cluster),
                    begin
                        N = list_to_atom(Name),
                        not lists:member(N, [node() | nodes()])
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
    [N || Name <- ice_config:get(cluster),
          begin
              N = list_to_atom(Name),
              lists:member(N, nodes())
          end].
