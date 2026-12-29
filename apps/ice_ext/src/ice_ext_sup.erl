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
    %% Playlists exist only when the config names a data directory; the
    %% child is omitted entirely otherwise, so no node without the
    %% <playlists> element ever starts Mnesia.
    Edge = case ice_edge:enabled() of
        true -> [#{id => ice_edge, start => {ice_edge, start_link, []}}];
        false -> []
    end,
    Children = Edge ++ [#{id => ice_cluster, start => {ice_cluster, start_link, []}}]
                ++ case ice_library:dir() of
                       undefined -> [];
                       _ -> [#{id => ice_playlists_sup, start => {ice_playlists_sup, start_link, []}}]
                   end,
    {ok, {SupFlags, Children}}.
