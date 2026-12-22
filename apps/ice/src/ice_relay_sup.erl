%%%-------------------------------------------------------------------
%% @doc One child per configured relay plus the master poller.
%% @end
%%%-------------------------------------------------------------------
-module(ice_relay_sup).

-behaviour(supervisor).

-export([start_link/0]).
-export([init/1]).

start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    Relays = [#{id => {ice_relay, I}, start => {ice_relay, start_link, [R]},
                restart => permanent, shutdown => 5000, type => worker}
              || {I, R} <- lists:enumerate(ice_config:get(relays))],
    %% The master poller only exists when a master is configured.
    Master = case ice_config:get(master) of
        M when map_size(M) > 0 ->
            [#{id => ice_relay_master, start => {ice_relay_master, start_link, [M]},
               restart => permanent, shutdown => 5000, type => worker}];
        _ ->
            []
    end,
    {ok, {#{strategy => one_for_one, intensity => 10, period => 10}, Master ++ Relays}}.
