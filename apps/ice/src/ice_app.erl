%%%-------------------------------------------------------------------
%% @doc ice application entry. Loads the config, then starts the supervisor.
%% @end
%%%-------------------------------------------------------------------
-module(ice_app).

-behaviour(application).

-export([start/2, stop/1]).

start(_StartType, _StartArgs) ->
    Path = config_path(),
    case ice_config:load(Path) of
        {ok, Warnings} ->
            case start_supervisor() of
                {ok, Pid} -> lists:foreach(fun(W) -> ice_log:warning("~s", [W]) end, Warnings), {ok, Pid};
                Error -> Error
            end;
        {error, Reason} ->
            {error, {config_invalid, Reason}}
    end.

stop(_State) ->
    ok.

config_path() ->
    case os:getenv("ICE_CONFIG") of
        P when is_list(P), P =/= "" -> P;
        _ -> application:get_env(ice, config_file, "apps/ice/config/icecast.xml")
    end.

start_supervisor() ->
    case ice_sup:start_link() of
        {ok, Pid} ->
            install_sighup(),
            {ok, Pid};
        Error ->
            Error
    end.

%% Reload the config and reopen the logs, like Icecast on a HUP signal.
install_sighup() ->
    catch os:set_signal(sighup, handle).
