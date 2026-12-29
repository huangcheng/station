%%% The play order: albums (directories or zip archives) stay whole and
%%% in track order; albums come in directory order or shuffled.
-module(playout_order_tests).

-include_lib("eunit/include/eunit.hrl").

t(Album, Name) ->
    #{ref => filename:join(Album, Name), title => Name, album => Album, name => Name, kind => file}.

artist_album_tree_plays_albums_in_order_test() ->
    Cat = [t("/m/Artist A/Album 1", "12 Finale.flac"),
           t("/m/Artist B/Album 1", "01 Opening.flac"),
           t("/m/Artist A/Album 2", "01 Overture.flac"),
           t("/m/Artist A/Album 1", "02 Theme.flac"),
           t("/m/Artist A/Album 1", "01 Intro.flac")],
    Names = [maps:get(name, X) || X <- playout_order:sort(Cat)],
    %% Album 1 comes before Album 2 comes before Artist B, and within an
    %% album the track numbers are natural (2 before 12).
    ?assertEqual(["01 Intro.flac", "02 Theme.flac", "12 Finale.flac",
                  "01 Overture.flac", "01 Opening.flac"], Names).

natural_numbers_test() ->
    ?assert(playout_order:natural("track 2") < playout_order:natural("track 10")),
    ?assert(playout_order:natural("Album 2") < playout_order:natural("Album 10")),
    ?assertEqual(playout_order:natural("Abc"), playout_order:natural("abc")).

shuffle_keeps_each_album_whole_test() ->
    Cat = lists:append([[t("/m/Artist A/Album 1", N ++ ".flac") || N <- ["01", "02", "03"]],
                        [t("/m/Artist B/Album 1", N ++ ".flac") || N <- ["01", "02", "03"]],
                        [t("/m/Artist C/Album 1", N ++ ".flac") || N <- ["01", "02", "03"]]]),
    Played = playout_order:shuffle_albums(Cat),
    %% Same nine tracks, each album's three still consecutive and in order.
    AlbumOf = fun(X) -> maps:get(album, X) end,
    Names = [maps:get(name, X) || X <- Played],
    ?assertEqual(lists:sort([maps:get(name, X) || X <- Cat]), lists:sort(Names)),
    Blocks = split_blocks(Played),
    ?assertEqual(3, length(Blocks)),
    [?assertEqual([maps:get(album, hd(B)) || _ <- B], [maps:get(album, X) || X <- B]) || B <- Blocks],
    [?assertEqual(["01.flac", "02.flac", "03.flac"], [maps:get(name, X) || X <- B]) || B <- Blocks].

split_blocks([]) -> [];
split_blocks([T | Rest]) ->
    A = maps:get(album, T),
    {Same, Others} = lists:splitwith(fun(X) -> maps:get(album, X) =:= A end, Rest),
    [[T | Same] | split_blocks(Others)].

album_boundary_test() ->
    A = #{album => "a", name => "1"},
    B = #{album => "b", name => "1"},
    C = #{album => "b", name => "2"},
    rand:seed(exsss, {5, 13, 21}),
    [?assertEqual([B, C, A], playout_order:shuffle_albums([A, C, B], A))
     || _ <- lists:seq(1, 20)],
    ?assertEqual([B, C], playout_order:shuffle_albums([C, B], C)).

artist_boundary_test() ->
    Previous = #{album => "a", artist => "Band"},
    Same = #{album => "b", artist => "BAND"},
    Other = #{album => "c", artist => "Other"},
    [?assertEqual([Other, Same], playout_order:shuffle_albums([Same, Other], Previous))
     || _ <- lists:seq(1, 20)],
    ?assertEqual([Same], playout_order:shuffle_albums([Same], Previous)).
