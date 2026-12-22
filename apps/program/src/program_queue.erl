%%%-------------------------------------------------------------------
%% @doc The play order. Holds the scanner's catalog and the pending
%% queue; when the queue runs dry it is refilled from the catalog, sorted
%% or with a fresh shuffle of everything, so nothing repeats until all
%% has played. New tracks append to what is already queued.
%% @end
%%%-------------------------------------------------------------------
-module(program_queue).

-behaviour(gen_server).

-export([start_link/0, set_catalog/1, next/0, skip/0, now/0, upcoming/0, catalog/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(SERVER, ?MODULE).

-type track() :: #{ref := string(), title := string(), kind := file | zip_member}.

-record(state, {
    catalog = [] :: [track()],
    pending = [] :: [track()],
    current :: track() | undefined,
    decoder :: pid() | undefined,
    since :: erlang:monotonic_time() | undefined
}).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?SERVER}, ?MODULE, [], []).

%% The scanner's latest catalog. Tracks already queued stay queued; new
%% ones are appended in catalog order.
-spec set_catalog([track()]) -> ok.
set_catalog(Catalog) ->
    gen_server:cast(?SERVER, {set_catalog, Catalog}).

%% The next track, refilling from the catalog when the queue is dry.
-spec next() -> {ok, track()} | empty.
next() ->
    gen_server:call(?SERVER, next).

%% End the current track now.
-spec skip() -> ok.
skip() ->
    gen_server:cast(?SERVER, skip).

%% What is playing: #{title, ref, since_ms}, or idle.
-spec now() -> map() | idle.
now() ->
    gen_server:call(?SERVER, now).

-spec upcoming() -> [track()].
upcoming() ->
    gen_server:call(?SERVER, upcoming).

-spec catalog() -> [track()].
catalog() ->
    gen_server:call(?SERVER, catalog).

init([]) ->
    {ok, #state{}}.

handle_call(next, _From, #state{pending = [T | Rest]} = S) ->
    {reply, {ok, T}, S#state{pending = Rest, current = T, since = erlang:monotonic_time()}};
handle_call(next, _From, #state{catalog = []} = S) ->
    {reply, empty, S};
handle_call(next, _From, #state{catalog = Cat} = S) ->
    [T | Rest] = refill(Cat),
    {reply, {ok, T}, S#state{pending = Rest, current = T, since = erlang:monotonic_time()}};
handle_call(now, _From, #state{current = undefined} = S) ->
    {reply, idle, S};
handle_call(now, _From, #state{current = T, since = Since} = S) ->
    {reply, T#{since_ms => erlang:monotonic_time() - Since}, S};
handle_call(upcoming, _From, S) ->
    {reply, S#state.pending, S};
handle_call(catalog, _From, S) ->
    {reply, S#state.catalog, S};
handle_call(_Request, _From, S) ->
    {reply, ok, S}.

handle_cast({set_catalog, Cat}, #state{pending = Pending, current = Current} = S) ->
    %% What is queued keeps its order; tracks new to the catalog follow
    %% in play order. The track playing now is not new, and a queued
    %% track the catalog no longer has still plays: it may be read already.
    Known = [maps:get(ref, T) || T <- Pending, is_map(T)]
        ++ [maps:get(ref, Current) || is_map(Current)],
    %% New tracks enter in play order: sorted, or drawn from a shuffle.
    New = refill([T || T <- Cat, not lists:member(maps:get(ref, T), Known)]),
    {noreply, S#state{catalog = Cat, pending = Pending ++ New}};
handle_cast(skip, #state{decoder = undefined} = S) ->
    {noreply, S};
handle_cast(skip, #state{decoder = D} = S) ->
    D ! skip,
    {noreply, S};
handle_cast({set_decoder, Pid}, S) ->
    {noreply, S#state{decoder = Pid}};
handle_cast(_Msg, S) ->
    {noreply, S}.

handle_info(_Info, S) ->
    {noreply, S}.

terminate(_Reason, _S) -> ok.

code_change(_OldVsn, S, _Extra) -> {ok, S}.

%% A fresh pass through the catalog in play order: by title, or drawn
%% from a shuffle of everything.
refill(Cat) ->
    case program_env:get(order, sorted) of
        shuffle -> shuffle(Cat, []);
        _ -> lists:sort(fun(A, B) -> maps:get(title, A) =< maps:get(title, B) end, Cat)
    end.

shuffle([], Acc) -> lists:reverse(Acc);
shuffle(L, Acc) ->
    N = rand:uniform(length(L)),
    {Before, [T | After]} = lists:split(N - 1, L),
    shuffle(Before ++ After, [T | Acc]).
