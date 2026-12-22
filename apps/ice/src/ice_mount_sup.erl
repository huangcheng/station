%%%-------------------------------------------------------------------
%% @doc Simple one-for-one supervisor: one child per live mount.
%% @end
%%%-------------------------------------------------------------------
-module(ice_mount_sup).

-behaviour(supervisor).

-export([start_link/0]).
-export([init/1]).

start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    Child = #{
        id => ice_mount,
        start => {ice_mount, start_link, []},
        restart => temporary,
        shutdown => 5000,
        type => worker
    },
    {ok, {#{strategy => simple_one_for_one, intensity => 100, period => 10}, [Child]}}.
