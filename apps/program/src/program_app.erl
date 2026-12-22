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
            case program_sup:start_link() of
                {ok, Pid} -> {ok, Pid};
                Error -> Error
            end;
        {error, Reason} ->
            {error, {program_config, Reason}}
    end.

stop(_State) ->
    ok.
