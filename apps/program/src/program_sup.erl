%%%-------------------------------------------------------------------
%% @doc program supervisor: the queue and the scanner first, then the
%% encoder, the source client, and the control API.
%% @end
%%%-------------------------------------------------------------------
-module(program_sup).

-behaviour(supervisor).

-export([start_link/0]).
-export([init/1]).

-define(SERVER, ?MODULE).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    supervisor:start_link({local, ?SERVER}, ?MODULE, []).

init([]) ->
    process_flag(trap_exit, true),
    SupFlags = #{strategy => one_for_all, intensity => 10, period => 10},
    Children = [
        #{id => program_queue, start => {program_queue, start_link, []}},
        #{id => program_scanner, start => {program_scanner, start_link, []}}
    ],
    {ok, {SupFlags, Children}}.
