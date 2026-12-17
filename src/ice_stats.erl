%%%-------------------------------------------------------------------
%% @doc Server statistics. Counters and per-source stats; Task 3 fills in
%% the icestats tree. Task 1 only needs the process to exist.
%% @end
%%%-------------------------------------------------------------------
-module(ice_stats).

-behaviour(gen_server).

-export([start_link/0]).

-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

init([]) ->
    {ok, #{}}.

handle_call(_Request, _From, State) -> {reply, ok, State}.
handle_cast(_Msg, State) -> {noreply, State}.
handle_info(_Info, State) -> {noreply, State}.
