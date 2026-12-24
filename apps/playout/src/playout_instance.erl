%%%-------------------------------------------------------------------
%% @doc One playlist on the air: an encoder, a queue and a SOURCE client
%% for a single playlist, on the mount "/" ++ Name.
%%
%% The three address each other by pid, never by a registered name, so
%% many instances run side by side. The order is the playlist's own.
%%
%% A supervisor's children are started by the supervisor, so a child
%% cannot be handed the pid of a child that starts after it. Each child
%% is instead handed the supervisor's own pid, which init knows, and
%% looks its siblings up through it (sibling/2). rest_for_one keeps the
%% lookups valid: a part that dies takes the parts after it down and up
%% again with it, and a lookup made after that finds the new pids.
%% @end
%%%-------------------------------------------------------------------
-module(playout_instance).

-behaviour(supervisor).

-export([start_link/3, sibling/2]).
-export([init/1]).

%% Name is the playlist's name and the mount's last segment. Order is
%% the playlist's. Tracks is the playlist's tracks, the scanner's maps
%% in play order.
-spec start_link(string(), sorted | shuffle, [map()]) -> {ok, pid()} | {error, term()}.
start_link(Name, Order, Tracks) ->
    supervisor:start_link(?MODULE, {Name, Order, Tracks}).

%% The pid of a part of an instance: the encoder, the queue or the source.
%% undefined while the part is not running, so a caller must cope.
-spec sibling(pid(), playout_encoder | playout_queue | playout_source) -> pid() | undefined.
sibling(Sup, Id) ->
    case lists:keyfind(Id, 1, supervisor:which_children(Sup)) of
        {Id, Pid, _, _} when is_pid(Pid) -> Pid;
        _ -> undefined
    end.

init({Name, Order, Tracks}) ->
    process_flag(trap_exit, true),
    SupFlags = #{strategy => rest_for_one, intensity => 5, period => 10},
    Sup = self(),
    {ok, {SupFlags, [
        #{id => playout_encoder, start => {playout_encoder, start_link, [no_register]}},
        #{id => playout_queue, start => {playout_queue, start_link, [Name, Order, Sup, Tracks]}},
        #{id => playout_source, start => {playout_source, start_link, [Name, Sup]}}
    ]}}.
