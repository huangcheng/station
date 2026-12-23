%%%-------------------------------------------------------------------
%% @doc program supervisor: the queue and the scanner first, then the
%% encoder, the source client, and the control API.
%% @end
%%%-------------------------------------------------------------------
-module(program_sup).

-behaviour(supervisor).

-export([start_link/0, start_link/1]).
-export([init/1]).

-define(SERVER, ?MODULE).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    start_link(children()).

-spec start_link([supervisor:child_spec()]) -> {ok, pid()} | {error, term()}.
start_link(Children) ->
    supervisor:start_link({local, ?SERVER}, ?MODULE, Children).

children() ->
    [
        #{id => program_queue, start => {program_queue, start_link, []}},
        #{id => program_encoder, start => {program_encoder, start_link, []}},
        #{id => program_source, start => {program_source, start_link, []}},
        #{id => program_scanner, start => {program_scanner, start_link, []}},
        #{id => program_api, start => {program_api, start_link, []}}
    ].

init(Children) ->
    process_flag(trap_exit, true),
    SupFlags = #{strategy => one_for_all, intensity => 10, period => 10},
    {ok, {SupFlags, Children}}.
