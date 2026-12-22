%%%-------------------------------------------------------------------
%% @doc Extensions supervisor: one child per extension. Today the cluster.
%% @end
%%%-------------------------------------------------------------------
-module(ice_ext_sup).

-behaviour(supervisor).

-export([start_link/0]).
-export([init/1]).

-define(SERVER, ?MODULE).

start_link() ->
    supervisor:start_link({local, ?SERVER}, ?MODULE, []).

init([]) ->
    process_flag(trap_exit, true),
    SupFlags = #{strategy => one_for_one, intensity => 10, period => 10},
    Children = [
        #{id => ice_cluster, start => {ice_cluster, start_link, []}}
    ],
    {ok, {SupFlags, Children}}.
