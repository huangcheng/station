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

-export([start_link/0, peers/0]).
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
-spec peers() -> [pid()].
peers() ->
    case ets:info(?SCOPE) of
        undefined -> [];
        _ -> pg:get_members(?SCOPE, ?GROUP) -- [self()]
    end.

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
        false -> _ = net_kernel:connect_node(Name);
        true -> ok
    end,
    {noreply, S};
handle_info({nodeup, Node, _}, S) ->
    ice_log:info("cluster: node up ~s", [Node]),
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

%% Connect every configured peer that is not already connected; the
%% ones that refuse are retried by the nodedown path on their timer.
connect_missing(S) ->
    Missing = [N || Name <- ice_config:get(cluster),
                    begin
                        N = list_to_atom(Name),
                        not lists:member(N, [node() | nodes()])
                    end],
    [case net_kernel:connect_node(N) of
         true -> ok;
         false -> erlang:send_after(?RETRY_MS, self(), {retry, N})
     end || N <- Missing],
    S.
