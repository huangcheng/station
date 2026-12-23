%%%-------------------------------------------------------------------
%% @doc program application entry. Reads PROGRAM_* from the environment
%% into the application env (env vars win), then starts the supervisor.
%% @end
%%%-------------------------------------------------------------------
-module(program_app).

-behaviour(application).

-export([start/2, stop/1]).

start(_StartType, _StartArgs) ->
    program_env:import(),
    case program_env:validate() of
        ok ->
            program_sup:start_link();
        %% program is optional: the release starts it on every node, and a
        %% node without PROGRAM_DIR must still boot as a station. The
        %% supervisor starts with no children, so nothing runs and no mount
        %% appears; a node with the env gets the full pipeline.
        {error, Reason} when Reason =:= dir_not_set; Reason =:= password_not_set ->
            logger:info("program: idle (~p)", [Reason]),
            program_sup:start_link([]);
        {error, Reason} ->
            {error, {program_config, Reason}}
    end.

stop(_State) ->
    ok.
