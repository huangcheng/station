%%% Selectors resolve to tracks: one entry's matches in album order,
%%% entries concatenated, a track in two entries once.
-module(ice_playlists_resolve_tests).

-include_lib("eunit/include/eunit.hrl").
-include("ice_playlists.hrl").

%% Every selector type, over a hand-built index.
selector_types_test() ->
    Ts = [t("lib/ost/01.flac", "First", "HOYO-MiX", "OST", "Soundtrack", 1),
          t("lib/ost/02.flac", "Second", "HOYO-MiX", "OST", "Soundtrack", 2),
          t("lib/pop/01.mp3", "Sun", "Lana", "Pop", "pop ", 1),
          t("zip:lib/archive.zip!a/01.flac", "Zip", "HOYO-MiX", "Zipped", "OST", 1)],
    ?assertEqual(["lib/ost/01.flac", "lib/ost/02.flac", "zip:lib/archive.zip!a/01.flac"],
                 refs(ice_playlists_resolve:tracks([{artist, "hoyo-mix"}], sorted, Ts))),
    ?assertEqual(["lib/pop/01.mp3"], refs(ice_playlists_resolve:tracks([{album, " pop "}], sorted, Ts))),
    ?assertEqual(["lib/ost/01.flac", "lib/ost/02.flac"], refs(ice_playlists_resolve:tracks([{genre, "Soundtrack"}], sorted, Ts))),
    ?assertEqual(["zip:lib/archive.zip!a/01.flac"], refs(ice_playlists_resolve:tracks([{track, "zip:lib/archive.zip!a/01.flac"}], sorted, Ts))),
    %% a folder holds its files and the members of the archive in it
    ?assertEqual(["zip:lib/archive.zip!a/01.flac"], refs(ice_playlists_resolve:tracks([{folder, "lib/archive"}], sorted, Ts))),
    ?assertEqual(["lib/ost/01.flac", "lib/ost/02.flac", "lib/pop/01.mp3", "zip:lib/archive.zip!a/01.flac"],
                 refs(ice_playlists_resolve:tracks([{folder, "lib"}], sorted, Ts))).

%% The same track reached through two entries appears once, at its first
%% entry's place.
overlap_dedupes_test() ->
    Ts = [t("a/1", "A", "X", "Album", "Rock", 1), t("a/2", "B", "X", "Album", "Rock", 2), t("b/1", "C", "Y", "Other", "Pop", 1)],
    ?assertEqual(["a/1", "a/2", "b/1"],
                 refs(ice_playlists_resolve:tracks([{artist, "X"}, {genre, "Rock"}, {artist, "Y"}], sorted, Ts))).

%% Entries play in order; within an entry, album then track number then
%% title. An album with no track numbers falls back to title.
album_order_test() ->
    Ts = [t("x/10", "Zed", "A", "Two", "G", 10), t("x/2", "Second", "A", "Two", "G", 2),
          t("y/1", "Beta", "B", "One", "G", 1), t("y/2", "Alpha", "B", "One", "G", 1),
          t("z/1", "Zulu", "C", "NoTags", "G", undefined), t("z/2", "Alpha", "C", "NoTags", "G", undefined),
          t("w/1", "Lone", "D", undefined, "G", undefined)],
    %% albums in name order: "NoTags" < "One" < "Two"; the untagged album
    %% (no track numbers) by title; the album-less track last (keyed by ref)
    ?assertEqual(["z/2", "z/1", "y/2", "y/1", "x/2", "x/10", "w/1"],
                 refs(ice_playlists_resolve:tracks([{genre, "G"}], sorted, Ts))),
    %% entries are concatenated, each sorted on its own
    ?assertEqual(["y/2", "y/1", "a/1"],
                 refs(ice_playlists_resolve:tracks([{artist, "B"}, {track, "a/1"}], sorted,
                                                   Ts ++ [t("a/1", "A", "X", "Album", "Rock", 1)]))).

%% Shuffle permutes whole albums: every album's tracks stay contiguous
%% and in track order, over many draws.
albums_stay_whole_under_shuffle_test() ->
    Ts = [t("p/1", "P1", "X", "P", "G", 1), t("p/2", "P2", "X", "P", "G", 2), t("p/3", "P3", "X", "P", "G", 3),
          t("q/1", "Q1", "X", "Q", "G", 1), t("q/2", "Q2", "X", "Q", "G", 2),
          t("r/1", "R1", "Y", "R", "G", 1)],
    %% every draw yields the same three runs, in some order
    Runs = [lists:sort(albums_of(ice_playlists_resolve:tracks([{genre, "G"}], shuffle, Ts))) || _ <- lists:seq(1, 40)],
    ?assertEqual([[["p/1", "p/2", "p/3"], ["q/1", "q/2"], ["r/1"]]], lists:usort(Runs)),
    %% and the whole set is still there
    ?assertEqual(6, length(ice_playlists_resolve:tracks([{genre, "G"}], shuffle, Ts))).

%% A selector matching nothing yields nothing; nothing at all yields
%% nothing.
empty_match_test() ->
    Ts = [t("a/1", "A", "X", "Album", "Rock", 1)],
    ?assertEqual([], refs(ice_playlists_resolve:tracks([{artist, "nobody"}], sorted, Ts))),
    ?assertEqual([], refs(ice_playlists_resolve:tracks([], sorted, Ts))).

%% A track with no tags is its own album and sorts by title.
untagged_tracks_test() ->
    Ts = [t("u/2", "B", undefined, undefined, undefined, undefined), t("u/1", "A", undefined, undefined, undefined, undefined)],
    ?assertEqual(["u/1", "u/2"], refs(ice_playlists_resolve:tracks([{folder, "u"}], sorted, Ts))).

%% ---- helpers ----

t(Ref, Title, Artist, Album, Genre, No) ->
    #track{ref = Ref, title = Title, artist = Artist, album = Album, genre = Genre, track_no = No, kind = file}.

refs(Tracks) -> [R || #track{ref = R} <- Tracks].

%% The runs of one album in a resolved list.
albums_of(Tracks) ->
    albums_of(Tracks, []).

albums_of([], Acc) -> lists:reverse(Acc);
albums_of([#track{album = A} = T | Rest], Acc) ->
    {Same, Others} = lists:splitwith(fun(#track{album = B}) -> B =:= A end, [T | Rest]),
    albums_of(Others, [[R || #track{ref = R} <- Same] | Acc]).
