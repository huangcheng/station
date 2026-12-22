%%%-------------------------------------------------------------------
%% @doc Registry for live mounts on this node: name -> pid. A public ETS
%% table so every connection process can find a mount without a call.
%% whereis/1 also asks ice_hooks, so an extension can name a mount that
%% lives elsewhere; the core itself only knows its own.
%% @end
%%%-------------------------------------------------------------------
-module(ice_mount_registry).

-behaviour(gen_server).

%% This module's whereis/1 shadows the BIF; make every bare call the local one.
-compile({no_auto_import, [whereis/1]}).

-export([start_link/0, whereis/1, register/2, unregister/1, local_mounts/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(TABLE, ?MODULE).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

%% The pid serving Mount: this node's, or whatever an extension knows.
-spec whereis(binary()) -> pid() | undefined.
whereis(Mount) ->
    Local = case ets:lookup(?TABLE, Mount) of
                [{_, Pid}] -> Pid;
                [] -> undefined
            end,
    ice_hooks:whereis_mount(Mount, Local).

-spec register(binary(), pid()) -> {ok, reference()} | {error, mount_in_use}.
register(Mount, Pid) ->
    gen_server:call(?MODULE, {register, Mount, Pid}).

-spec unregister(binary()) -> ok.
unregister(Mount) ->
    gen_server:cast(?MODULE, {unregister, Mount}).

%% Mounts whose home is this node: [{Name, Pid}].
-spec local_mounts() -> [{binary(), pid()}].
local_mounts() ->
    case ets:info(?TABLE) of
        undefined -> [];
        _ -> ets:tab2list(?TABLE)
    end.

%% ------------------------------------------------------------------

init([]) ->
    %% erlang:whereis/1: the process registry, not the mount table.
    Owner = case erlang:whereis(ice_sup) of undefined -> self(); Pid -> Pid end,
    case ets:info(?TABLE) of
        undefined -> ets:new(?TABLE, [named_table, public, set, {read_concurrency, true}, {heir, Owner, none}]);
        _ -> ets:delete_all_objects(?TABLE)
    end,
    {ok, #{}}.

handle_call({register, Mount, Pid}, _From, State) ->
    case whereis(Mount) of
        undefined ->
            Ref = erlang:monitor(process, Pid),
            ets:insert(?TABLE, {Mount, Pid}),
            {reply, {ok, Ref}, State#{Mount => Ref}};
        _ ->
            {reply, {error, mount_in_use}, State}
    end;
handle_call(_Request, _From, State) ->
    {reply, ok, State}.

handle_cast({unregister, Mount}, State) ->
    ets:delete(?TABLE, Mount),
    {noreply, maps:remove(Mount, State)};
handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info({'DOWN', Ref, process, _, _}, State) ->
    Mounts = [M || {M, R} <- maps:to_list(State), R =:= Ref],
    lists:foreach(fun(M) -> ets:delete(?TABLE, M) end, Mounts),
    {noreply, maps:without(Mounts, State)};
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.
