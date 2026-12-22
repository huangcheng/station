%%%-------------------------------------------------------------------
%% @doc Top-level supervisor: logging, stats, then the mount supervisor and
%% one listener per configured listen socket.
%% @end
%%%-------------------------------------------------------------------
-module(ice_sup).

-behaviour(supervisor).

-export([start_link/0]).
-export([init/1]).

-define(SERVER, ?MODULE).

start_link() ->
    supervisor:start_link({local, ?SERVER}, ?MODULE, []).

init([]) ->
    process_flag(trap_exit, true),
    SupFlags = #{
        strategy => one_for_one,
        intensity => 10,
        period => 10
    },
    Children = [
        #{id => ice_table_heir, start => {ice_hooks, start_heir, []}, restart => permanent, shutdown => brutal_kill},
        #{id => ice_log, start => {ice_log, start_link, [logging_config()]}},
        #{id => ice_stats, start => {ice_stats, start_link, []}},
        #{id => ice_auth, start => {ice_auth, start_link, []}},
        #{id => ice_mount_registry, start => {ice_mount_registry, start_link, []}},
        #{id => ice_mount_sup, start => {ice_mount_sup, start_link, []}},
        #{id => ice_relay_sup, start => {ice_relay_sup, start_link, []}},
        #{id => ice_yp, start => {ice_yp, start_link, []}}
    ] ++ listener_children(),
    {ok, {SupFlags, Children}}.

%% One ice_listener per <listen-socket>, in config order.
listener_children() ->
    Sockets = case ice_config:get(listen_sockets) of
        [] -> [#{port => 8000}];
        L -> L
    end,
    [#{id => {ice_listener, I}, start => {ice_listener, start_link, [S]}}
     || {I, S} <- lists:enumerate(Sockets)].

%% Merge <logging> with the logdir from <paths> for the logger.
logging_config() ->
    L = ice_config:get(logging),
    P = ice_config:get(paths),
    L#{logdir => maps:get(logdir, P, "./logs")}.
