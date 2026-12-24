%%%-------------------------------------------------------------------
%% @doc One playlist on the air: an encoder, a queue and a SOURCE client
%% for a single playlist, on the mount "/" ++ Name.
%%
%% The three address each other by pid, never by a registered name, so
%% many instances run side by side. The order is the playlist's own.
%%
%% The queue and the source need each other: the queue asks the source
%% whether anyone can hear before it starts a track, and the source tells
%% the queue when it connects. playout_registry resolves that without a
%% start-up cycle: each looks the other up by the playlist's name once
%% both are running.
%% @end
%%%-------------------------------------------------------------------
-module(playout_instance).

-behaviour(supervisor).

-export([start_link/3, spec/2, name/1]).
-export([init/1]).

%% Name is the playlist's name and the mount's last segment. Order is
%% the playlist's. Tracks is the playlist's tracks, the scanner's maps
%% in play order.
-spec start_link(string(), sorted | shuffle, [map()]) -> {ok, pid()} | {error, term()}.
start_link(Name, Order, Tracks) ->
    supervisor:start_link(?MODULE, {Name, Order, Tracks}).

%% A child spec for the instances supervisor.
-spec spec(string(), sorted | shuffle) -> supervisor:child_spec().
spec(Name, Order) ->
    #{id => {playout_instance, Name}, start => {?MODULE, start_link, [Name, Order, []]},
      restart => transient}.

%% The registered name of an instance's part, for the registry.
-spec name(string()) -> {playout_instance, string()}.
name(Name) -> {playout_instance, Name}.

init({Name, Order, Tracks}) ->
    process_flag(trap_exit, true),
    SupFlags = #{strategy => one_for_all, intensity => 5, period => 10},
    %% rest_for_one: the encoder comes first, and a restart of any part
    %% restarts the parts after it, which are the ones holding its pid.
    {ok, {SupFlags#{strategy => rest_for_one}, [
        #{id => playout_encoder, start => {playout_encoder, start_link, [no_register]}},
        #{id => playout_queue, start => {playout_queue, start_link, [Name, Order, Name, encoder]}},
        #{id => playout_source, start => {playout_source, start_link, [Name, Name, queue]}}
    ]}}.
