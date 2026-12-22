%%%-------------------------------------------------------------------
%% @doc ice_ext application entry: starts the extension supervisor.
%% @end
%%%-------------------------------------------------------------------
-module(ice_ext_app).

-behaviour(application).

-export([start/2, stop/1]).

start(_StartType, _StartArgs) ->
    ice_ext_sup:start_link().

stop(_State) ->
    ok.
