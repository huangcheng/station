%%%-------------------------------------------------------------------
%% @doc Play order for a music tree: albums are directories (or zip
%% archives), kept whole and in track order; albums come in directory
%% order or shuffled, never chopped up. Names are compared naturally,
%% so track 2 comes before track 10.
%% @end
%%%-------------------------------------------------------------------
-module(playout_order).

-export([sort/1, shuffle_albums/1, shuffle_albums/2, key/1, album/1, name/1, natural/1]).

%% The catalog in play order: album directory, then file name, naturally.
-spec sort([map()]) -> [map()].
sort(Tracks) ->
    lists:sort(fun(A, B) -> key(A) =< key(B) end, Tracks).

%% Albums shuffled, the tracks of each album in order and contiguous: a
%% fresh draw of whole albums each pass, so nothing repeats until every
%% album has played.
-spec shuffle_albums([map()]) -> [map()].
shuffle_albums(Tracks) ->
    shuffle_albums(Tracks, undefined).

%% Avoid an immediate album repeat across passes without splitting an album.
-spec shuffle_albums([map()], map() | undefined) -> [map()].
shuffle_albums(Tracks, Previous) ->
    Groups = shuffle_list(albums(sort(Tracks))),
    Ordered = case Groups of
        [[First | _] = Group, _ | _] when is_map(Previous) ->
            case album(First) =:= album(Previous) of
                true -> tl(Groups) ++ [Group];
                false -> Groups
            end;
        _ -> Groups
    end,
    space_artists(Ordered, Previous, []).

%% Keep whole albums, preferring a new artist when another album is available.
space_artists([], _, Acc) -> lists:append(lists:reverse(Acc));
space_artists([Group | Tail] = Groups, Previous, Acc) ->
    Artist = artist(Previous),
    Same = fun([Track | _]) -> Artist =/= undefined andalso artist(Track) =:= Artist end,
    case lists:splitwith(Same, Groups) of
        {_, []} -> lists:append(lists:reverse(Acc, Groups));
        {[], _} -> space_artists(Tail, lists:last(Group), [Group | Acc]);
        {Before, [Next | After]} ->
            %% Preserve the no-repeat rule at the pass boundary.
            case Acc =:= [] andalso album(hd(Next)) =:= album(Previous) of
                true -> space_artists(Tail, lists:last(Group), [Group | Acc]);
                false -> space_artists(Before ++ After, lists:last(Next), [Next | Acc])
            end
    end.

artist(#{artist := A}) when is_list(A), A =/= [] -> string:casefold(A);
artist(_) -> undefined.

%% {AlbumKey, NameKey}: a total order on tracks.
-spec key(map()) -> {[term()], [term()]}.
key(Track) ->
    {natural(album(Track)), natural(name(Track))}.

%% The album a track belongs to: its directory, or the zip archive its
%% member lives in. A track without one is its own album.
-spec album(map()) -> string().
album(Track) ->
    maps:get(album, Track, maps:get(ref, Track, "")).

%% The track's name within the album: the file name or zip member path.
-spec name(map()) -> string().
name(Track) ->
    maps:get(name, Track, maps:get(title, Track, "")).

%% A comparison key for a string: runs of digits become integers so they
%% compare as numbers, and everything else is lowercased text. Numbers
%% sort before text at the same position ({0, N} < {1, S}).
-spec natural(string() | binary()) -> [term()].
natural(Value) when is_binary(Value) ->
    natural(binary_to_list(Value));
natural(Value) ->
    tokenize(string:lowercase(Value), []).

tokenize([], Acc) ->
    lists:reverse(Acc);
tokenize([C | Rest], Acc) when C >= $0, C =< $9 ->
    {Digits, Rest2} = lists:splitwith(fun(X) -> X >= $0 andalso X =< $9 end, [C | Rest]),
    tokenize(Rest2, [{0, list_to_integer(Digits)} | Acc]);
tokenize(Str, Acc) ->
    {Text, Rest} = lists:splitwith(fun(X) -> not (X >= $0 andalso X =< $9) end, Str),
    tokenize(Rest, [{1, Text} | Acc]).

%% Split a sorted list into consecutive runs of the same album.
albums([]) -> [];
albums([T | Rest]) ->
    A = album(T),
    {Same, Others} = lists:splitwith(fun(X) -> album(X) =:= A end, Rest),
    [[T | Same] | albums(Others)].

shuffle_list([]) -> [];
shuffle_list(L) ->
    N = rand:uniform(length(L)),
    {Before, [H | After]} = lists:split(N - 1, L),
    [H | shuffle_list(Before ++ After)].
