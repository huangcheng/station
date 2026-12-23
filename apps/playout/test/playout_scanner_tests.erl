-module(playout_scanner_tests).

-include_lib("eunit/include/eunit.hrl").

scan_finds_files_and_zip_members_test() ->
    Dir = playout_test_helpers:tmpdir("scan"),
    ok = playout_test_helpers:make_flac(filename:join(Dir, "a.flac"), "Artist", "A"),
    ok = playout_test_helpers:make_zip(filename:join(Dir, "album.zip"),
                                       [{"one.flac", "Artist", "One"}, {"two.flac", "Artist", "Two"}]),
    ok = file:make_dir(filename:join(Dir, "nested")),
    ok = playout_test_helpers:make_flac(filename:join(Dir, "nested/b.flac"), "Artist", "B"),
    Cat = playout_scanner:scan(Dir),
    Refs = [maps:get(ref, T) || T <- Cat],
    ?assertEqual([2, 2], [length([R || R <- Refs, string:str(R, "zip:") =:= 1]),
                          length([R || R <- Refs, string:str(R, "zip:") =:= 0])]),
    %% Files carry their title tag; zip members their stem until decoded.
    ?assertEqual(["A", "B", "one", "two"], [maps:get(title, T) || T <- Cat]),
    ?assertEqual([file, file, zip_member, zip_member], [maps:get(kind, T) || T <- Cat]).

missing_directory_is_empty_not_fatal_test() ->
    ?assertEqual([], playout_scanner:scan("/nonexistent/playout-test-dir")).

zip_that_is_not_an_archive_is_skipped_test() ->
    Dir = playout_test_helpers:tmpdir("badzip"),
    ok = filelib:ensure_dir(filename:join(Dir, "x.zip")),
    ok = file:write_file(filename:join(Dir, "x.zip"), <<"this is not a zip">>),
    ok = playout_test_helpers:make_flac(filename:join(Dir, "ok.flac"), "A", "Ok"),
    %% The title comes from the file's tag.
    ?assertMatch([#{title := "Ok"}], playout_scanner:scan(Dir)).

%% A library tree: artist directories, album directories inside them.
%% The catalog keeps each album's tracks together, in track order.
artist_album_tree_scan_test() ->
    Dir = playout_test_helpers:tmpdir("tree"),
    ok = filelib:ensure_dir(filename:join([Dir, "Artist A", "Album 1", "x"])),
    ok = filelib:ensure_dir(filename:join([Dir, "Artist A", "Album 2", "x"])),
    ok = filelib:ensure_dir(filename:join([Dir, "Artist B", "Album 1", "x"])),
    [ok = playout_test_helpers:make_flac(filename:join([Dir, A, B, N ++ ".flac"]), A, N)
     || {A, B, N} <- [{"Artist A", "Album 1", "02 Theme"}, {"Artist A", "Album 1", "01 Intro"},
                      {"Artist A", "Album 2", "01 Overture"}, {"Artist B", "Album 1", "01 Opening"}]],
    Cat = playout_scanner:scan(Dir),
    ?assertEqual(["01 Intro", "02 Theme", "01 Overture", "01 Opening"],
                 [maps:get(title, T) || T <- playout_order:sort(Cat)]),
    %% Each track carries its album (the directory) and its name in it.
    [First | _] = playout_order:sort(Cat),
    ?assertEqual(filename:join([Dir, "Artist A", "Album 1"]), maps:get(album, First)),
    ?assertEqual("01 Intro.flac", maps:get(name, First)).
