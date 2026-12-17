%%%-------------------------------------------------------------------
%% @doc Registry for live mounts: name -> pid. A tiny public ETS table so
%% every connection process can find a mount without a call.
%% @end
%%%-------------------------------------------------------------------
-module(ice_mount_registry).

-behaviour(gen_server).

-export([start_link/0, whereis/1, register/2, unregister/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-define(TABLE, ?MODULE).

start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-spec whereis(binary()) -> pid() | undefined.
whereis(Mount) ->
    case ets:lookup(?TABLE, Mount) of
        [{_, Pid}] -> Pid;
        [] -> undefined
    end.

register(Mount, Pid) ->
    gen_server:call(?MODULE, {register, Mount, Pid}).

unregister(Mount) ->
    gen_server:cast(?MODULE, {unregister, Mount}).

init([]) ->
    ets:new(?TABLE, [named_table, public, set, {read_concurrency, true}]),
    {ok, #{}}.

handle_call({register, Mount, Pid}, _From, State) ->
    case ets:member(?TABLE, Mount) of
        true ->
            {reply, {error, mount_in_use}, State};
        false ->
            Ref = erlang:monitor(process, Pid),
            ets:insert(?TABLE, {Mount, Pid}),
            {reply, {ok, Ref}, State#{Mount => Ref}}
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
