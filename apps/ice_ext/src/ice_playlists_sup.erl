%%%-------------------------------------------------------------------
%% @doc The playlists supervisor. It owns Mnesia: the schema migration
%% runs before the supervisor starts, so a failed migration makes
%% start_link fail and ice_ext_sup reports it rather than the node running
%% on a half-applied schema. Then the store, which the API and the
%% index, the instances and the JSON API build on.
%%
%% ice_ext_sup starts this child only when the config carries a
%% <playlists> dir; a node without the element never touches Mnesia.
%% @end
%%%-------------------------------------------------------------------
-module(ice_playlists_sup).

-behaviour(supervisor).

-export([start_link/0, init/1]).

-define(SERVER, ?MODULE).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    Dir = ice_library:dir(),
    ok = ice_playlists_schema:migrate(Dir),
    %% The schema exists from here: seed a fresh directory from the
    %% config, and tell the scanner the roots in force.
    ok = ice_playlists_hooks:seed_roots(),
    ok = ice_playlists_hooks:announce_roots(),
    %% files past the grace period leave the trash for good
    {ok, _} = ice_maintenance:expire(),
    supervisor:start_link({local, ?SERVER}, ?MODULE, []).

init([]) ->
    process_flag(trap_exit, true),
    SupFlags = #{strategy => one_for_all, intensity => 5, period => 10},
    Children = [
        #{id => ice_playlists_store, start => {ice_playlists_store, start_link, []}},
        %% The index follows the scanner's catalog into the store.
        #{id => ice_library_index, start => {ice_library_index, start_link, []}},
        #{id => ice_playlists_api, start => {ice_playlists_api, start_link, []}}
    ],
    {ok, {SupFlags, Children}}.
