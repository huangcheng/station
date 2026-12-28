%%%-------------------------------------------------------------------
%% @doc Playlists, their entries and the library index, over Mnesia.
%%
%% Every write publishes {playlist_changed, Name, ResolvedTracks} to the
%% subscribers: an empty list for a delete. A write here is the effect;
%% nothing polls. The track index is replaced wholesale from each scan
%% message, which re-resolves every playlist against it.
%% @end
%%%-------------------------------------------------------------------
-module(ice_playlists_store).

-include("ice_playlists.hrl").

%% get/1 is the store's lookup by name; it is not erlang:get/1.
-compile({no_auto_import, [get/1]}).

-export([start_link/0, subscribe/1, clear/0]).
-export([list/0, get/1, entries/1, create/3, replace/3, delete/1]).
-export([set_tracks/1, tracks/0, find/1, resolve/1, roots/0, set_roots/1, problems/0, trash/0]).
-export([valid/1]).

-behaviour(gen_server).

-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(SERVER, ?MODULE).

-define(TYPES, [artist, album, genre, folder, track]).

%% ------------------------------------------------------------------
%% Process: the subscription list. The tables are accessed directly.
%% ------------------------------------------------------------------

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?SERVER}, ?MODULE, [], []).

%% Receive {playlist_changed, Name, [#track{}]} on every write and on every
%% library rescan that changes a playlist's resolution.
-spec subscribe(pid()) -> ok.
subscribe(Pid) ->
    gen_server:call(?SERVER, {subscribe, Pid}).

%% Empty every table. For tests and for a fresh index.
-spec clear() -> ok.
clear() ->
    %% clear_table is transactional on its own; wrapping it nests.
    {atomic, ok} = mnesia:clear_table(playlist),
    {atomic, ok} = mnesia:clear_table(playlist_entry),
    {atomic, ok} = mnesia:clear_table(track),
    ok.

init([]) -> {ok, #{subs => [], problems => #{}}}.

handle_call({subscribe, Pid}, _From, S) ->
    _ = erlang:monitor(process, Pid),
    {reply, ok, S#{subs => lists:usort([Pid | maps:get(subs, S)])}};
handle_call(subscribers, _From, S) -> {reply, maps:get(subs, S), S};
handle_call(problems, _From, S) ->
    %% one row per file, newest report first
    Rows = [#{ref => Ref, reason => Reason, at => At, seq => Seq}
            || {Ref, #{reason := Reason, at := At, seq := Seq}} <- maps:to_list(maps:get(problems, S))],
    Newest = fun(#{at := A, seq := Sa}, #{at := B, seq := Sb}) -> {A, Sa} >= {B, Sb} end,
    {reply, [maps:remove(seq, R) || R <- lists:sort(Newest, Rows)], S};
handle_call(_Request, _From, S) -> {reply, ok, S}.

handle_cast(_Msg, S) -> {noreply, S}.

%% A subscription by plain message, from a process in another app that
%% must not call into this one: playout's bridge. Registered like the
%% call, and watched the same way, so a subscriber that dies is not
%% mailed again.
handle_info({subscribe, Pid}, S) when is_pid(Pid) ->
    _ = erlang:monitor(process, Pid),
    {noreply, S#{subs => lists:usort([Pid | maps:get(subs, S)])}};
%% A file the station could not play, reported by playout's decoder or
%% queue by message. The latest report per file is kept; a later success
%% clears it.
handle_info({problem, Ref, solved}, S) ->
    {noreply, S#{problems => maps:remove(Ref, maps:get(problems, S))}};
handle_info({problem, Ref, Reason}, S) when is_list(Ref) ->
    %% A sequence number beside the timestamp: two reports in the same
    %% second have no order by time alone.
    Seq = maps:get(problem_seq, S, 0) + 1,
    Row = #{reason => reason_text(Reason), at => erlang:system_time(second), seq => Seq},
    {noreply, S#{problems => maps:put(Ref, Row, maps:get(problems, S)), problem_seq => Seq}};
handle_info({'DOWN', _MRef, process, Pid, _}, S) ->
    {noreply, S#{subs => maps:get(subs, S) -- [Pid]}};
handle_info(_Info, S) -> {noreply, S}.

terminate(_Reason, _S) -> ok.
code_change(_OldVsn, S, _Extra) -> {ok, S}.

%% Subscribers receive {playlist_changed, Name, Order, Refs}: refs, not
%% records, so playout can match them against its own catalog without
%% sharing ice_ext's record definition. Refs are in play order.
publish(Name, Resolved) ->
    Subs = case whereis(?SERVER) of
              undefined -> [];
              P -> gen_server:call(P, subscribers, infinity)
          end,
    Order = case get(Name) of
                {ok, #playlist{order = O}} -> O;
                _ -> sorted
            end,
    Refs = [R || #track{ref = R} <- Resolved],
    [Pid ! {playlist_changed, Name, Order, Refs} || Pid <- Subs],
    ok.

%% ------------------------------------------------------------------
%% Reads
%% ------------------------------------------------------------------

-spec list() -> [#playlist{}].
list() ->
    mnesia:dirty_select(playlist, [{#playlist{_ = '_'}, [], ['$_']}]).

-spec get(string()) -> {ok, #playlist{}} | {error, not_found}.
get(Name) ->
    case mnesia:dirty_read(playlist, Name) of
        [P] -> {ok, P};
        [] -> {error, not_found}
    end.

%% The library's roots in force. {ok, []} when the row is not there yet.
-spec roots() -> {ok, [string()]}.
roots() ->
    case mnesia:dirty_read(library_roots, roots) of
        [#library_roots{roots = R}] -> {ok, R};
        [] -> {ok, []}
    end.

%% Replace the roots, and tell the scanner: the library is rescanned at
%% once, the index follows, and every playlist is resolved against it.
-spec set_roots([string()]) -> ok.
set_roots(Roots) ->
    {atomic, ok} = mnesia:transaction(fun() -> mnesia:write(library_roots, #library_roots{roots = Roots}, write) end),
    ok = ice_playlists_hooks:announce_roots(),
    ok.

%% What is in the trash.
-spec trash() -> {ok, [#trashed_file{}]}.
trash() ->
    {ok, mnesia:dirty_select(trashed_file, [{#trashed_file{_ = '_'}, [], ['$_']}])}.

%% The files the station could not play, newest first. Keyed by file,
%% since a file's unreadability is a fact about the library; a later
%% success clears it.
-spec problems() -> [#{ref => string(), reason => binary(), at => integer()}].
problems() ->
    case whereis(?SERVER) of
        undefined -> [];
        _ -> gen_server:call(?SERVER, problems)
    end.

%% A reason as short text, without the braces a tuple prints with: it is
%% read on a maintenance page.
reason_text({decoder_failed, Detail}) -> iolist_to_binary(["decoder_failed,", io_lib:format("~w", [Detail])]);
reason_text({ffmpeg_exit, Status}) -> iolist_to_binary(io_lib:format("ffmpeg_exit,~w", [Status]));
reason_text(Other) -> iolist_to_binary(io_lib:format("~w", [Other])).

%% The selectors of a playlist, in play order.
-spec entries(string()) -> [{atom(), string()}].
entries(Name) ->
    Entries = mnesia:dirty_select(playlist_entry,
                                  [{#playlist_entry{playlist = Name, _ = '_'}, [], ['$_']}]),
    [{Type, Value} || #playlist_entry{type = Type, value = Value}
                          <- lists:keysort(#playlist_entry.position, Entries)].

-spec tracks() -> [#track{}].
tracks() ->
    mnesia:dirty_select(track, [{#track{_ = '_'}, [], ['$_']}]).

-spec find(fun((#track{}) -> boolean())) -> [#track{}].
find(Pred) ->
    [T || T <- tracks(), Pred(T)].

%% ------------------------------------------------------------------
%% Writes
%% ------------------------------------------------------------------

-spec create(string(), sorted | shuffle, [{atom(), string()}]) ->
    {ok, #playlist{}} | {error, exists | {invalid_entry, term()}}.
create(Name, Order, Entries) ->
    case valid(Entries) of
        ok -> write_new(Name, Order, Entries);
        Error -> Error
    end.

-spec replace(string(), sorted | shuffle, [{atom(), string()}]) ->
    ok | {error, not_found | {invalid_entry, term()}}.
replace(Name, Order, Entries) ->
    case valid(Entries) of
        ok ->
            case get(Name) of
                {ok, _} ->
                    {atomic, ok} = mnesia:transaction(fun() -> write_entries(Name, Order, Entries) end),
                    publish(Name, resolve(Name)),
                    ok;
                Error -> Error
            end;
        Error -> Error
    end.

-spec delete(string()) -> ok | {error, not_found}.
delete(Name) ->
    case get(Name) of
        {ok, _} ->
            {atomic, ok} = mnesia:transaction(
                             fun() ->
                                     mnesia:delete({playlist, Name}),
                                     [mnesia:delete({playlist_entry, K})
                                      || #playlist_entry{key = K} <- mnesia:index_read(playlist_entry, Name, #playlist_entry.playlist)],
                                     ok
                             end),
            publish(Name, []),
            ok;
        Error -> Error
    end.

write_new(Name, Order, Entries) ->
    Fun = fun() ->
                  case mnesia:read(playlist, Name, write) of
                      [_] -> mnesia:abort(exists);
                      [] -> write_entries(Name, Order, Entries)
                  end
          end,
    case mnesia:transaction(Fun) of
        {atomic, ok} -> publish(Name, resolve(Name)), get(Name);
        {aborted, exists} -> {error, exists}
    end.

write_entries(Name, Order, Entries) ->
    Now = erlang:system_time(second),
    ok = mnesia:write(playlist, #playlist{name = Name, order = Order, updated_at = Now}, write),
    %% One key per entry: {playlist, position}. A shorter list leaves the
    %% positions past its end to be dropped.
    Old = [I || #playlist_entry{position = I} <- mnesia:index_read(playlist_entry, Name, #playlist_entry.playlist)],
    [mnesia:delete({playlist_entry, {Name, I}}) || I <- Old, I > length(Entries)],
    [mnesia:write(playlist_entry,
                  #playlist_entry{key = {Name, I}, playlist = Name, position = I, type = T, value = V},
                  write)
     || {I, {T, V}} <- lists:zip(lists:seq(1, length(Entries)), Entries)],
    ok.

-spec valid([{atom(), string()}]) -> ok | {error, {invalid_entry, term()}}.
valid(Entries) ->
    case [{T, V} || {T, V} <- Entries, not (lists:member(T, ?TYPES) andalso is_string(V) andalso V =/= "")] of
        [] -> ok;
        [Bad | _] -> {error, {invalid_entry, Bad}}
    end.

is_string(S) when is_list(S) -> io_lib:printable_list(unicode:characters_to_list(S));
is_string(_) -> false.

%% ------------------------------------------------------------------
%% The index
%% ------------------------------------------------------------------

%% Replace the whole index. Every playlist is re-resolved against it,
%% since a rescan may add or remove tracks under any selector. The old
%% rows go first, outside the write transaction: clear_table nests.
-spec set_tracks([#track{}]) -> ok.
set_tracks(Tracks) ->
    {atomic, ok} = mnesia:clear_table(track),
    {atomic, ok} = mnesia:transaction(fun() -> [mnesia:write(track, T, write) || T <- Tracks], ok end),
    [publish(P#playlist.name, resolve(P#playlist.name)) || P <- list()],
    ok.

%% What a playlist selects, resolved against the current index: every
%% matching track once, in index order. The per-selector ordering and the
%% shuffle are applied by ice_playlists_resolve, which swaps this in place.
%% A playlist's tracks in play order: the selectors resolved against the
%% index, ordered as the playlist asks.
resolve(#playlist{name = N, order = O}) ->
    ice_playlists_resolve:tracks(entries(N), O);
resolve(Name) ->
    case get(Name) of
        {ok, P} -> resolve(P);
        _ -> []
    end.
