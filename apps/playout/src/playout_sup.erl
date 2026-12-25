%%%-------------------------------------------------------------------
%% @doc playout supervisor: the queue and the scanner first, then the
%% encoder, the source client, and the control API.
%% @end
%%%-------------------------------------------------------------------
-module(playout_sup).

-behaviour(supervisor).

-export([start_link/0, start_link/1, playlist_children/0]).
-export([init/1]).

-define(SERVER, ?MODULE).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    start_link(children()).

-spec start_link([supervisor:child_spec()]) -> {ok, pid()} | {error, term()}.
start_link(Children) ->
    supervisor:start_link({local, ?SERVER}, ?MODULE, Children).

%% One scan of the library for every instance, the instances
%% supervisor, and the bridge that drives it from the playlists.
playlist_children() ->
    [
        #{id => playout_instances_sup, start => {playout_instances_sup, start_link, []},
          type => supervisor},
        #{id => playout_instances, start => {playout_instances, start_link, []}},
        #{id => playout_scanner, start => {playout_scanner, start_link, []}}
    ].

%% The single mount and the playlists are not alternatives: a real host
%% streams PLAYOUT_DIR on one mount and its playlists on others. So the
%% bridge runs beside the single instance, and the scanner serves both.
children() ->
    [
        #{id => playout_instances_sup, start => {playout_instances_sup, start_link, []},
          type => supervisor},
        #{id => playout_instances, start => {playout_instances, start_link, []}},
        #{id => playout_queue, start => {playout_queue, start_link, []}},
        #{id => playout_encoder, start => {playout_encoder, start_link, []}},
        #{id => playout_source, start => {playout_source, start_link, []}},
        #{id => playout_scanner, start => {playout_scanner, start_link, []}},
        #{id => playout_api, start => {playout_api, start_link, []}}
    ].

init(Children) ->
    process_flag(trap_exit, true),
    SupFlags = #{strategy => one_for_all, intensity => 10, period => 10},
    {ok, {SupFlags, Children}}.
