%%%-------------------------------------------------------------------
%% @doc The play order. Holds the scanner's catalog and the pending
%% queue; when the queue runs dry it is refilled from the catalog, sorted
%% or with a fresh shuffle of everything, so nothing repeats until all
%% has played. New tracks append to what is already queued.
%% @end
%%%-------------------------------------------------------------------
-module(playout_queue).

-behaviour(gen_server).

-export([start_link/0, start_link/4, set_catalog/1, set_catalog/2, set_playlist/3, next/0, skip/0, skip/1, now/0, now/1, upcoming/0, catalog/0, play/0, track_done/1,
         decoder/0, source_connected/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(SERVER, ?MODULE).

-type track() :: #{ref := string(), title := string(), kind := file | zip_member}.

-record(state, {
    %% The instance's settings: a name to log under, and the order a
    %% refill uses. The single instance has neither and reads the env.
    name = "playout" :: string(),
    order :: sorted | shuffle | undefined,
    %% An instance's source client and encoder; the single queue uses the
    %% registered ones. An instance's queue resolves them through its
    %% supervisor, so they stay right across restarts.
    sup :: pid() | undefined,
    catalog = [] :: [track()],
    pending = [] :: [track()],
    current :: track() | undefined,
    decoder :: pid() | undefined,
    failures = 0 :: non_neg_integer(),
    since :: erlang:monotonic_time() | undefined
}).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?SERVER}, ?MODULE, [], []).

%% An instance's queue, not registered: the instance holds the pid.
%% Order is this playlist's, not the env's.
%% Sup is the instance's supervisor, through which the queue finds the
%% instance's encoder (which its decoders feed) and source client (which
%% it asks whether anyone can hear). Tracks is the playlist, the
%% scanner's maps in play order.
-spec start_link(string(), sorted | shuffle, pid(), [track()]) -> {ok, pid()} | {error, term()}.
start_link(Name, Order, Sup, Tracks) ->
    gen_server:start_link(?MODULE, {instance, Name, Order, Sup, Tracks}, []).

%% The scanner's latest catalog. Tracks already queued stay queued; new
%% ones are appended in catalog order.
-spec set_catalog([track()]) -> ok.
set_catalog(Catalog) ->
    gen_server:cast(?SERVER, {set_catalog, Catalog}).

%% For an instance's queue, which is not registered.
-spec set_catalog(pid(), [track()]) -> ok.
set_catalog(Queue, Catalog) ->
    gen_server:cast(Queue, {set_catalog, Catalog}).

-spec set_playlist(pid(), sorted | shuffle, [track()]) -> ok.
set_playlist(Queue, Order, Tracks) ->
    gen_server:cast(Queue, {set_playlist, Order, Tracks}).

%% The next track, refilling from the catalog when the queue is dry.
-spec next() -> {ok, track()} | empty.
next() ->
    gen_server:call(?SERVER, next).

%% End the current track now.
-spec skip() -> ok.
skip() ->
    gen_server:cast(?SERVER, skip).

%% For an instance's queue, which is not registered.
-spec skip(pid()) -> ok.
skip(Queue) ->
    gen_server:cast(Queue, skip).

%% The pid of the decoder playing now, for tests.
-spec decoder() -> pid() | undefined.
decoder() -> gen_server:call(?SERVER, decoder).

%% What is playing: #{title, ref, since_ms}, or idle.
-spec now() -> map() | idle.
now() ->
    gen_server:call(?SERVER, now).

%% For an instance's queue, which is not registered.
-spec now(pid()) -> map() | idle.
now(Queue) ->
    gen_server:call(Queue, now).

-spec upcoming() -> [track()].
upcoming() ->
    gen_server:call(?SERVER, upcoming).

-spec catalog() -> [track()].
catalog() ->
    gen_server:call(?SERVER, catalog).

init([]) ->
    process_flag(trap_exit, true),
    {ok, #state{}};
init({instance, Name, Order, Sup, Tracks}) ->
    process_flag(trap_exit, true),
    {ok, #state{name = Name, order = Order, sup = Sup, catalog = Tracks}}.

%% The source client connected: start playing if nothing is.
-spec source_connected() -> ok.
source_connected() ->
    gen_server:cast(?SERVER, play).

%% Start the next track when nothing is playing; the queue is the
%% decoder's owner, so a track that ends or fails comes back here.
-spec play() -> ok.
play() ->
    gen_server:cast(?SERVER, play).

-spec track_done(pid()) -> ok.
track_done(Pid) ->
    gen_server:cast(?SERVER, {track_done, Pid}).

handle_call(next, _From, #state{pending = [T | Rest]} = S) ->
    {reply, {ok, T}, S#state{pending = Rest, current = T, since = erlang:monotonic_time()}};
handle_call(next, _From, #state{catalog = []} = S) ->
    {reply, empty, S};
handle_call(next, _From, #state{catalog = Cat} = S) ->
    [T | Rest] = next_pass(Cat, S),
    {reply, {ok, T}, S#state{pending = Rest, current = T, since = erlang:monotonic_time()}};
handle_call(now, _From, #state{current = undefined} = S) ->
    {reply, idle, S};
handle_call(now, _From, #state{current = T, since = Since} = S) ->
    %% milliseconds, as the field's name says: monotonic_time() is in
    %% native units, nanoseconds on this machine
    Elapsed = erlang:convert_time_unit(erlang:monotonic_time() - Since, native, millisecond),
    {reply, T#{since_ms => Elapsed}, S};
handle_call(upcoming, _From, S) ->
    {reply, S#state.pending, S};
handle_call(decoder, _From, S) -> {reply, S#state.decoder, S};
handle_call(catalog, _From, S) ->
    {reply, S#state.catalog, S};
handle_call(_Request, _From, S) ->
    {reply, ok, S}.

%% Repeated scanner notifications must not restart the rotation.
handle_cast({set_playlist, Order, Cat}, #state{order = Order, catalog = Cat} = S) ->
    {noreply, S};
handle_cast({set_playlist, Order, Cat}, #state{current = Current} = S) ->
    %% Keep the decoder running, but drop pending tracks from the old slot.
    Updated = S#state{order = Order, catalog = Cat},
    Remaining = [T || T <- Cat, Current =:= undefined orelse
                                  maps:get(ref, T) =/= maps:get(ref, Current)],
    {noreply, Updated#state{pending = next_pass(Remaining, Updated)}};
handle_cast({set_catalog, Cat}, #state{pending = Pending, current = Current} = S) ->
    %% What is queued keeps its order; tracks new to the catalog follow
    %% in play order. The track playing now is not new, and a queued
    %% track the catalog no longer has still plays: it may be read already.
    Known = [maps:get(ref, T) || T <- Pending, is_map(T)]
        ++ [maps:get(ref, Current) || is_map(Current)],
    %% New tracks enter in play order: sorted, or drawn from a shuffle.
    New = refill([T || T <- Cat, not lists:member(maps:get(ref, T), Known)], order_of(S)),
    {noreply, S#state{catalog = Cat, pending = Pending ++ New}};
handle_cast(skip, #state{decoder = undefined} = S) ->
    {noreply, S};
handle_cast(skip, #state{decoder = D} = S) ->
    D ! skip,
    {noreply, S};
handle_cast({set_decoder, Pid}, S) ->
    {noreply, S#state{decoder = Pid}};
handle_cast(play, #state{decoder = undefined} = S) ->
    {noreply, maybe_start(S)};
handle_cast(play, S) ->
    {noreply, S};
handle_cast({track_done, _}, S) ->
    {noreply, S};
handle_cast(_Msg, S) ->
    {noreply, S}.

%% A decoder that exited (normally at the end of its track, or with a
%% failure the queue logs) hands over to the next one. Nothing stops
%% the queue: an undecodable file is a skipped track, not a crash.
%% Tracks do not advance while nobody can hear: the source client tells
%% the queue when it connects, and the queue only starts a track then.
handle_info({'EXIT', Pid, Reason}, #state{decoder = Pid} = S) ->
    case Reason of
        normal -> ok;
        shutdown -> ok;
        _ -> logger:warning("playout: track ended abnormally: ~p", [Reason])
    end,
    {noreply, maybe_start(S#state{decoder = undefined})};
handle_info({'EXIT', _, _}, S) ->
    {noreply, S};
handle_info(_Info, S) ->
    {noreply, S}.

terminate(_Reason, _S) -> ok.

code_change(_OldVsn, S, _Extra) -> {ok, S}.

%% A fresh pass through the catalog in play order: by title, or drawn
%% from a shuffle of everything.
%% A fresh pass in play order: albums whole and in track order, in
%% directory order ("sorted") or with whole albums shuffled ("shuffle");
%% never an album chopped into pieces and scattered.
next_pass(Cat, S) ->
    case order_of(S) of
        shuffle -> playout_order:shuffle_albums(Cat, S#state.current);
        Order -> refill(Cat, Order)
    end.

refill(Cat, shuffle) -> playout_order:shuffle_albums(Cat);
refill(Cat, _) -> playout_order:sort(Cat).


%% Pull the next track and start its decoder; an empty catalog leaves
%% the stream silent until the scanner finds something.
start_track(S) ->
    case next_track(S) of
        {ok, T, S1} ->
            %% A decoder that cannot even start (zip extraction failed, a
            %% missing file) must not take the queue with it: log, and go on
            %% to the next track. The counter bounds a directory of broken
            %% files so the queue cannot spin.
            case playout_decoder:start_link(T, encoder_of(S), S#state.name) of
                {ok, Pid} ->
                    _ = title_of(S, maps:get(title, T)),
                    S1#state{decoder = Pid};
                {error, Reason} ->
                    logger:warning("playout: cannot start ~ts: ~p", [maps:get(title, T), Reason]),
                    playout_decoder:report(T, Reason),
                    case S1#state.failures + 1 of
                        N when N >= 3 -> S1#state{decoder = undefined, failures = 0};
                        N -> start_track(S1#state{failures = N})
                    end
            end;
        {empty, S1} ->
            S1#state{decoder = undefined, failures = 0}
    end.

next_track(S) ->
    case S#state.pending of
        [T | Rest] -> {ok, T, S#state{pending = Rest, current = T, since = erlang:monotonic_time()}};
        [] when S#state.catalog =:= [] -> {empty, S#state{current = undefined}};
        [] ->
            [T | Rest] = next_pass(S#state.catalog, S),
            {ok, T, S#state{pending = Rest, current = T, since = erlang:monotonic_time()}}
    end.

%% The encoder a decoder feeds: an instance's own, or the registered one.
encoder_of(#state{sup = undefined}) -> playout_encoder;
encoder_of(#state{sup = Sup}) -> playout_instance:sibling(Sup, playout_encoder).

%% The instance's order, or the env's for the single queue.
order_of(#state{order = undefined}) -> playout_env:get(order, sorted);
order_of(#state{order = O}) -> O.

%% Start the next track only when a listener could hear it. Anything but
%% an explicit true means not connected: the source client answers during
%% its own shutdown too, and the queue must never crash on that.
maybe_start(S) ->
    case connected_of(S) of
        true -> start_track(S);
        false -> S
    end.

%% The instance's source by pid, the single instance's by name.
title_of(#state{sup = undefined}, Title) -> playout_source:title(Title);
title_of(#state{sup = Sup}, Title) ->
    case playout_instance:sibling(Sup, playout_source) of
        undefined -> ok;
        Pid -> playout_source:title(Pid, Title)
    end.

connected_of(#state{sup = undefined}) -> playout_source:connected() =:= true;
connected_of(#state{sup = Sup}) ->
    case playout_instance:sibling(Sup, playout_source) of
        undefined -> false;
        Pid -> playout_source:connected(Pid) =:= true
    end.
