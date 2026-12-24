-module(playout_scanner_tests).

-include_lib("eunit/include/eunit.hrl").

%% The rescan test waits for a rescan, which takes up to scan_ms; it
%% gets more than eunit's default five seconds.
rescan_test_() ->
    [{timeout, 30, {"rescan survives a subscribe and a catalog call", fun rescan_survives_subscribe_and_catalog_call/0}}].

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

%% The index needs artist, album tag, genre and track number off each
%% file; a zip member's tags are read when it is decoded, so they are
%% absent there until then.
tags_carried_on_tracks_test() ->
    Dir = playout_test_helpers:tmpdir("tags"),
    ok = playout_test_helpers:make_flac(filename:join(Dir, "a.flac"), "Artist", "A",
                                        [{"album", "B"}, {"genre", "G"}, {"track", "3"}]),
    [T] = playout_scanner:scan(Dir),
    ?assertEqual("Artist", maps:get(artist, T)),
    ?assertEqual("B", maps:get(album_tag, T)),
    ?assertEqual("G", maps:get(genre, T)),
    ?assertEqual(3, maps:get(track_no, T)).

%% The roots can arrive by message after boot, so a <playlists> config
%% loaded later is picked up without restarting the scanner.
library_roots_message_replaces_dir_test() ->
    A = playout_test_helpers:tmpdir("root-a"),
    B = playout_test_helpers:tmpdir("root-b"),
    ok = playout_test_helpers:make_flac(filename:join(A, "one.flac"), "X", "One"),
    ok = playout_test_helpers:make_flac(filename:join(B, "two.flac"), "X", "Two"),
    with_scanner(fun() ->
        playout_scanner ! {library_roots, [A, B]},
        ok = ice_test_helpers:await(fun() -> length(playout_scanner:catalog()) end, 2, 200),
        Cat = playout_scanner:catalog(),
        ?assertEqual(["One", "Two"], lists:sort([maps:get(title, T) || T <- Cat]))
    end).

%% A file added to a root the scanner already walked is still found: the
%% rescan outlives a subscribe and a catalog read. Both used to answer
%% without a timeout, which cancels the pending one, so the loop stopped
%% for good at the first of either and the library never grew again.
rescan_survives_subscribe_and_catalog_call() ->
    A = playout_test_helpers:tmpdir("root-grow"),
    %% A short interval, so the test waits a fraction of a second rather
    %% than the app's default of five.
    application:load(playout),
    Old = application:get_env(playout, scan_ms),
    application:set_env(playout, scan_ms, 200),
    try with_scanner(fun() ->
        playout_scanner ! {library_roots, [A]},
        ok = ice_test_helpers:await(fun() -> length(playout_scanner:catalog()) end, 0, 20),
        %% these two are what stopped the rescan
        ok = playout_scanner:subscribe(self()),
        ?assertEqual([], playout_scanner:catalog()),
        ok = playout_test_helpers:make_flac(filename:join(A, "late.flac"), "X", "Late"),
        ?assertMatch({catalog, [_]}, receive {catalog, _} = M -> M after 5000 -> nothing end),
        ?assertEqual(["Late"], [maps:get(title, T) || T <- playout_scanner:catalog()])
    end)
    after
        case Old of {ok, V} -> application:set_env(playout, scan_ms, V); _ -> application:unset_env(playout, scan_ms) end
    end.

%% A scanner that is stopped however the test ends: a failed assertion
%% must not leave it registered, or every test after it that starts the
%% playout app fails on the name.
with_scanner(Fun) ->
    {ok, _} = playout_scanner:start_link(),
    try Fun()
    after gen_server:stop(playout_scanner)
    end.
