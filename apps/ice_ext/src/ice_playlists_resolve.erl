%%%-------------------------------------------------------------------
%% @doc Playlist selectors resolved against the track index.
%%
%% Each entry's matches are sorted by album, track number and title, so
%% an album plays whole and in order; entries follow in playlist order; a
%% track reached through two entries appears once, at its first place.
%% `shuffle` permutes whole albums, never splitting one.
%%
%% The index is passed in, so this module is a pure function of it; the
%% store supplies its table. Sorting is by tags, not file names: a
%% playlist spans folders and archives, where the two disagree.
%% @end
%%%-------------------------------------------------------------------
-module(ice_playlists_resolve).

-export([tracks/2, tracks/3, key/1]).

-include("ice_playlists.hrl").

-type selector() :: {atom(), string()}.
-type order() :: sorted | shuffle.

%% The tracks of a playlist, from the store's index.
-spec tracks([selector()], order()) -> [#track{}].
tracks(Selectors, Order) ->
    tracks(Selectors, Order, ice_playlists_store:tracks()).

-spec tracks([selector()], order(), [#track{}]) -> [#track{}].
tracks(Selectors, Order, Index) ->
    Sorted = lists:append([entry(T, V, Index) || {T, V} <- Selectors]),
    Ordered = case Order of
                  sorted -> Sorted;
                  shuffle -> shuffle_albums(Sorted)
              end,
    dedupe(Ordered).

%% One entry's matches, in album order.
entry(Type, Value, Index) ->
    lists:sort(fun(A, B) -> key(A) =< key(B) end, [T || T <- Index, matches(T, Type, Value)]).

matches(#track{artist = A}, artist, V) -> normal(A) =:= normal(V);
matches(#track{album = A}, album, V) -> normal(A) =:= normal(V);
matches(#track{genre = G}, genre, V) -> normal(G) =:= normal(V);
matches(#track{ref = R}, track, V) -> R =:= V;
%% A folder holds its files, and the members of an archive in it.
matches(#track{ref = R}, folder, V) ->
    Prefix = string:trim(V),
    lists:prefix(Prefix, R) orelse archive_prefix(R, Prefix);
matches(_, _, _) -> false.

%% "zip:<archive>!<member>" is in a folder when the archive is.
archive_prefix("zip:" ++ Rest, Prefix) ->
    [Archive | _] = string:split(Rest, "!"),
    lists:prefix(Prefix, Archive);
archive_prefix(_, _) -> false.

%% {album, track_no, title}: a total order that keeps an album together.
%% A track without a track number follows the numbered ones of its album;
%% a track without an album is its own album, keyed by its ref.
-spec key(#track{}) -> {string(), {0, integer()} | {2, string()}, string()}.
key(#track{album = A, track_no = N, title = T, ref = R}) ->
    Album = case A of
                undefined -> R;
                _ -> A
            end,
    No = case N of
             undefined -> {2, ""};
             _ -> {0, N}
         end,
    {Album, No, case T of undefined -> ""; _ -> T end}.

normal(undefined) -> "";
normal(S) -> string:lowercase(string:trim(S)).

%% A track once, at its first place.
dedupe(Tracks) ->
    %% Kept is a different name from Tracks: a bound name on the left of a
    %% match is a comparison, not an assignment.
    {Kept, _} = lists:foldl(fun(#track{ref = R} = T, {Acc, Refs}) ->
                                    case maps:is_key(R, Refs) of
                                        true -> {Acc, Refs};
                                        false -> {[T | Acc], maps:put(R, true, Refs)}
                                    end
                            end, {[], #{}}, Tracks),
    lists:reverse(Kept).

%% Whole albums permuted, each album's tracks contiguous and in order.
shuffle_albums([]) -> [];
shuffle_albums(Sorted) ->
    albums(Sorted, []).

%% Split a sorted list into its runs of one album, shuffle the runs.
albums([], Acc) ->
    lists:append(shuffle(lists:reverse(Acc)));
albums([T | Rest], Acc) ->
    A = album_of(T),
    {Same, Others} = lists:splitwith(fun(X) -> album_of(X) =:= A end, Rest),
    albums(Others, [[T | Same] | Acc]).

album_of(T) -> element(1, key(T)).

shuffle([]) -> [];
shuffle(L) ->
    N = rand:uniform(length(L)),
    {Before, [H | After]} = lists:split(N - 1, L),
    [H | shuffle(Before ++ After)].
