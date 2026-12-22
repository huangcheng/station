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
    Local = case ets:info(ice_mounts) of
                undefined -> [];
                _ -> ets:tab2list(ice_mounts)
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
handle_info({nodeup, Node, _}, S) ->
    ice_log:info("cluster: node up ~s", [Node]),
    %% A peer that connects late did not see this node's mounts come up
    %% or their counters move: replay the mounts and publish their stats.
    replay_mounts(Node),
    [gen_server:cast(P, publish) || {_, P} <- mounts(), node(P) =:= node()],
    {noreply, S};
%% Peers send their mount announcements here; the registry is the owner.
handle_info({mount_up, _, _, _} = Msg, S) ->
    gen_server:cast(ice_mount_registry, Msg),
    {noreply, S};
handle_info({mount_down, _, _} = Msg, S) ->
    gen_server:cast(ice_mount_registry, Msg),
    {noreply, S};
handle_info({stats_publish, Mount, Counters, Props}, S) ->
    ice_stats:publish_apply(Mount, Counters, Props),
    {noreply, S};
handle_info({nodedown, Node, _}, S) ->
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

%% Send this node's own live mounts to a peer that just connected.
replay_mounts(Node) ->
    [Peer ! {mount_up, N, P, Props}
     || Peer <- peers(), node(Peer) =:= Node,
        {N, P} <- mounts(), node(P) =:= node(),
        {ok, Props} <- [ice_stats:get_source(N)]],
    ok.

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
         true -> ok;
         _ -> erlang:send_after(?RETRY_MS, self(), {retry, N})
     end || N <- Missing],
    S.
