%%%-------------------------------------------------------------------
%% @doc One child per playlist: a playout_instance, started and stopped
%% by playout_instances as playlists come and go.
%%
%% simple_one_for_one: a child is started by supervisor:start_child/2
%% with the arguments alone, which are applied to the one start function
%% below. The child's id is the template's, so the name of the playlist
%% an instance serves is held by playout_instances, not by this
%% supervisor's child list.
%% @end
%%%-------------------------------------------------------------------
-module(playout_instances_sup).

-behaviour(supervisor).

-export([start_link/0, start/1, stop/1]).
-export([init/1]).

-define(SERVER, ?MODULE).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    supervisor:start_link({local, ?SERVER}, ?MODULE, []).

%% Args is what playout_instance:start_link/3 takes: Name, Order, Tracks.
-spec start([term()]) -> {ok, pid()} | {error, term()}.
start(Args) ->
    supervisor:start_child(?SERVER, Args).

-spec stop(pid()) -> ok | {error, term()}.
stop(Pid) ->
    supervisor:terminate_child(?SERVER, Pid).

init([]) ->
    process_flag(trap_exit, true),
    %% An instance is transient: it is started because its playlist has
    %% tracks and is not restarted when it stops because they are gone.
    %% A crash is restarted.
    SupFlags = #{strategy => simple_one_for_one, intensity => 10, period => 10},
    Template = #{id => playout_instance, start => {playout_instance, start_link, []}, restart => transient},
    {ok, {SupFlags, [Template]}}.
