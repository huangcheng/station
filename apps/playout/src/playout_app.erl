%%%-------------------------------------------------------------------
%% @doc playout application entry. Reads PLAYOUT_* from the environment
%% into the application env (env vars win), then starts the supervisor.
%% @end
%%%-------------------------------------------------------------------
-module(playout_app).

-behaviour(application).

-export([start/2, stop/1]).

start(_StartType, _StartArgs) ->
    playout_env:import(),
    case playout_env:validate() of
        ok ->
            playout_sup:start_link();
        %% playout is optional: the release starts it on every node, and a
        %% node without PLAYOUT_DIR must still boot as a station. The
        %% scanner and the instances still start: they idle until the
        %% <playlists> config names library roots and the store publishes
        %% playlists, which this app learns by message, never by a call
        %% into ice_ext. No mount appears until a playlist does.
        {error, Reason} when Reason =:= dir_not_set; Reason =:= password_not_set ->
            logger:info("playout: no single instance (~p); instances only", [Reason]),
            playout_sup:start_link(playout_sup:playlist_children());
        {error, Reason} ->
            {error, {playout_config, Reason}}
    end.

stop(_State) ->
    ok.
