%%%-------------------------------------------------------------------
%% @doc The bridge between the playlists and the instances.
%%
%% playout never calls ice_ext and ice_ext never calls playout: the store
%% publishes {playlist_changed, Name, Order, Refs} to its subscribers,
%% and this process is one. It asks the store to subscribe it by
%% message, and asks the scanner the same way.
%%
%% Refs are the playlist's tracks in play order. They are matched
%% against the scanner's catalog, which carries what a decoder needs (a
%% file path or a zip member) and the index does not. An empty list
%% stops the instance: a playlist with nothing to play never mounts. A
%% change to a running instance hands it the new tracks; the track
%% playing finishes first, as the queue's set_playlist does.
%% @end
%%%-------------------------------------------------------------------
-module(playout_instances).

-behaviour(gen_server).

-export([start_link/0, playlist_changed/3, which_children/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(SERVER, ?MODULE).
-define(STORE, ice_playlists_store).
-define(SUP, playout_instances_sup).

-record(state, {
    %% name => {Order, Refs}: the latest change per playlist, held until
    %% the catalog has been seen once, then applied on every rescan.
    playlists = #{} :: #{string() => {sorted | shuffle, [string()]}},
    %% name => the pid of its instance's supervisor. simple_one_for_one
    %% gives every child the same id, so this is where a playlist's
    %% instance is found.
    instances = #{} :: #{string() => pid()},
    catalog = [] :: [map()],
    subscribed = false :: boolean()
}).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?SERVER}, ?MODULE, [], []).

%% A playlist changed: Refs is its tracks in play order. Exported so a
%% test, or anything else, can deliver a change without the store.
-spec playlist_changed(string(), sorted | shuffle, [string()]) -> ok.
playlist_changed(Name, Order, Refs) ->
    gen_server:cast(?SERVER, {playlist_changed, Name, Order, Refs}).

%% The playlists with an instance running.
-spec which_children() -> [string()].
which_children() ->
    gen_server:call(?SERVER, which_children).

init([]) ->
    process_flag(trap_exit, true),
    %% Subscribe for every later catalog, and take the current one too:
    %% the subscription is a cast, so the scanner's first scan can be
    %% published before it lands, and a scan that finds no change
    %% publishes nothing. Pulling once closes that gap.
    erlang:send_after(0, self(), catalog),
    erlang:send_after(0, self(), subscribe),
    {ok, #state{}}.

handle_call(which_children, _From, S) -> {reply, maps:keys(S#state.instances), S};
handle_call(_Request, _From, S) -> {reply, ok, S}.

handle_cast({playlist_changed, Name, Order, Refs}, S) ->
    {noreply, changed(Name, Order, Refs, S)};
handle_cast(_Msg, S) -> {noreply, S}.

%% The scanner's catalog: keep it, and bring every playlist up to date
%% against it. A track that appeared since the last scan now matches.
handle_info({catalog, Catalog}, S) when is_list(Catalog) ->
    S1 = S#state{catalog = Catalog},
    {noreply, maps:fold(fun(Name, {Order, Refs}, Acc) -> changed(Name, Order, Refs, Acc) end,
                        S1, S#state.playlists)};
%% The scanner's catalog now, and every change to it from here on. The
%% scanner is playout's own, so this is a call, not a message; it may
%% not be up yet, so its absence is retried.
handle_info(catalog, S) ->
    case whereis(playout_scanner) of
        undefined ->
            erlang:send_after(500, self(), catalog),
            {noreply, S};
        _ ->
            ok = playout_scanner:subscribe(self()),
            %% The first scan of a large library can outlast the default
            %% call timeout. Ask again rather than crash the bridge and,
            %% with it, the mounts.
            try playout_scanner:catalog() of
                Catalog ->
                    handle_info({catalog, Catalog}, S)
            catch
                exit:{timeout, {gen_server, call, _}} ->
                    erlang:send_after(1000, self(), catalog),
                    {noreply, S}
            end
    end;
handle_info(subscribe, #state{subscribed = false} = S) ->
    case whereis(?STORE) of
        undefined ->
            %% The store is not up (yet): try again. playout stays
            %% independent of ice_ext, which may not be on this node.
            erlang:send_after(1000, self(), subscribe),
            {noreply, S};
        Pid ->
            Pid ! {subscribe, self()},
            erlang:monitor(process, Pid),
            {noreply, S#state{subscribed = true}}
    end;
handle_info(subscribe, S) -> {noreply, S};
%% The store went away: subscribe again when it is back, so a restart of
%% either side re-establishes the bridge.
handle_info({'DOWN', _Ref, process, _Pid, _}, S) ->
    erlang:send_after(1000, self(), subscribe),
    {noreply, S#state{subscribed = false}};
%% The store publishes to its subscribers as a plain message.
handle_info({playlist_changed, Name, Order, Refs}, S) ->
    {noreply, changed(Name, Order, Refs, S)};
%% What a playlist's instance is playing, for a caller in another app:
%% a plain message, so the caller names itself for the answer. The
%% queue's own answer is passed through, with idle read as none.
handle_info({now, From, Name, Ref}, S) when is_pid(From) ->
    Playing = case maps:find(Name, S#state.instances) of
                  {ok, Sup} ->
                      case playout_instance:sibling(Sup, playout_queue) of
                          undefined -> none;
                          Q -> case playout_queue:now(Q) of idle -> none; Now -> Now end
                      end;
                  error -> none
              end,
    From ! {now, Ref, Playing},
    {noreply, S};
%% Stop the track with this ref if it is playing on any playlist, and
%% move on to the next: the station asks when a file is deleted. A plain
%% message, so the caller names itself for the answer. The answer is
%% always ok, whether or not the ref was playing.
handle_info({skip_track, From, Ref, Ref0}, S) when is_pid(From) ->
    [case playout_instance:sibling(Sup, playout_queue) of
         Q when is_pid(Q) ->
             case playout_queue:now(Q) of
                 #{ref := Playing} ->
                     %% Compare the bytes of the ref, not the list's shape.
                     %% The queue's ref comes from a filename, a list of
                     %% bytes; the API's has been through a UTF-8 binary
                     %% and back, and unicode:characters_to_binary/1 on a
                     %% byte list re-encodes every byte. With a non-ASCII
                     %% path the two lists never matched and a skip did
                     %% nothing: the whole production library is such paths.
                     case same_ref(Playing, Ref) of
                         true -> playout_queue:skip(Q);
                         false -> ok
                     end;
                 idle -> ok
             end;
         _ -> ok
     end || {_, Sup} <- maps:to_list(S#state.instances)],
    From ! {skip_track, Ref0, ok},
    {noreply, S};
handle_info(_Info, S) -> {noreply, S}.

%% A ref is a path. It can arrive as a list of bytes (a filename from the
%% OS), a list of codepoints (unicode:characters_to_list/1 on a binary), or
%% a binary. Comparing them as lists fails for a non-ASCII path, so both are
%% reduced to the same bytes first.
-spec same_ref(string() | binary(), string() | binary()) -> boolean().
same_ref(A, B) -> ref_bytes(A) =:= ref_bytes(B).

ref_bytes(B) when is_binary(B) -> B;
ref_bytes([]) -> <<>>;
ref_bytes(L) when is_list(L) ->
    case lists:max(L) =< 255 of
        true -> iolist_to_binary(L);
        false -> unicode:characters_to_binary(L)
    end.

terminate(_Reason, _S) -> ok.

code_change(_OldVsn, S, _Extra) -> {ok, S}.

%% ------------------------------------------------------------------
%% Applying a change
%% ------------------------------------------------------------------

%% An empty playlist stops its instance: it has nothing to play. A
%% playlist whose tracks the catalog does not have yet is another matter:
%% the scanner may simply not have reached them, so a running instance is
%% left as it is until they arrive. Stopping on that would cut a stream
%% whenever a change raced a rescan.
changed(Name, _Order, [], S) ->
    S1 = S#state{playlists = maps:put(Name, {sorted, []}, S#state.playlists)},
    stop(Name, S1);
changed(Name, Order, Refs, #state{catalog = Catalog} = S) ->
    S1 = S#state{playlists = maps:put(Name, {Order, Refs}, S#state.playlists)},
    case [T || R <- Refs, T <- Catalog, maps:get(ref, T) =:= R] of
        [] -> S1;
        Tracks -> start_or_update(Name, Order, Tracks, S1)
    end.

%% A running instance gets the new tracks; the queue keeps the track
%% playing and queues the rest. Otherwise one is started with them.
start_or_update(Name, Order, Tracks, S) ->
    case maps:find(Name, S#state.instances) of
        {ok, Sup} ->
            Q = playout_instance:sibling(Sup, playout_queue),
            case Q of
                undefined -> ok;
                _ -> ok = playout_queue:set_playlist(Q, Order, Tracks)
            end,
            S;
        error ->
            {ok, Pid} = playout_instances_sup:start([Name, Order, Tracks]),
            S#state{instances = maps:put(Name, Pid, S#state.instances)}
    end.

%% Stopped when its playlist has nothing to play. The pid is kept across
%% a crash: the supervisor restarts the instance, and the playlist's
%% tracks are applied again on the next catalog.
stop(Name, S) ->
    %% maps:take/2 answers {Value, Rest}, or error when the key is absent.
    case maps:take(Name, S#state.instances) of
        {Pid, Instances} ->
            ok = playout_instances_sup:stop(Pid),
            S#state{instances = Instances};
        error ->
            S
    end.
