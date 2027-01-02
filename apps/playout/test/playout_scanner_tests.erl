-module(playout_scanner_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("kernel/include/file.hrl").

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

persistent_index_test_() ->
    {timeout, 25, fun persistent_index/0}.

persistent_index() ->
    Dir = playout_test_helpers:tmpdir("cache"),
    Root = filename:join(Dir, "media"),
    Track = filename:join(Root, "clip.flac"),
    Other = filename:join(Root, "other.flac"),
    ok = playout_test_helpers:make_flac(Track, "Artist", "Original"),
    ok = playout_test_helpers:make_flac(Other, "Artist", "Other"),
    %% Let the second-resolution stat timestamps settle.
    timer:sleep(1100),
    Read = fun(Expected) ->
        with_scanner(fun() ->
            playout_scanner ! {library_roots, [Root], Dir},
            ok = ice_test_helpers:await(fun() ->
                [maps:get(title, T) || T <- playout_scanner:catalog()]
            end, Expected, 250)
        end)
    end,
    Path = os:getenv("PATH"),
    try
        Read(["Original", "Other"]),
        ?assertEqual(2, map_size(playout_tag_cache:load(Dir))),
        %% A cold scan without ffprobe can only return the filename.
        true = os:putenv("PATH", Dir),
        Read(["Original", "Other"]),
        true = os:putenv("PATH", Path),
        Replacement = filename:join(Dir, "replacement.flac"),
        ok = playout_test_helpers:make_flac(Replacement, "Artist", "Replaced"),
        ok = file:rename(Replacement, Track),
        ok = file:delete(Other),
        timer:sleep(1100),
        Read(["Replaced"]),
        ?assertEqual([Track], maps:keys(playout_tag_cache:load(Dir))),
        ok = file:write_file(filename:join(Dir, "playout-tags.cache"), <<"truncated">>),
        ?assertEqual(#{}, playout_tag_cache:load(Dir)),
        Read(["Replaced"]),
        ?assertEqual([Track], maps:keys(playout_tag_cache:load(Dir)))
    after
        os:putenv("PATH", Path),
        file:del_dir_r(Dir)
    end.

unmount_during_probe_test_() ->
    {timeout, 12, fun() ->
        Dir = playout_test_helpers:tmpdir("probe"),
        Path = os:getenv("PATH"),
        Flag = filename:join(Dir, "started"),
        Probe = filename:join(Dir, "ffprobe"),
        ok = file:write_file(Probe, ["#!/bin/sh\ntouch '", Flag, "'\nsleep 1\necho sample_rate=44100\necho TAG:title=Stale\n"]),
        ok = file:change_mode(Probe, 8#700),
        ok = file:write_file(filename:join(Dir, "media.flac"), <<>>),
        try
            os:putenv("PATH", Dir ++ ":" ++ Path),
            with_scanner(fun() ->
                ok = playout_scanner:subscribe(self()),
                playout_scanner ! {library_roots, [Dir]},
                ok = ice_test_helpers:await(fun() -> filelib:is_file(Flag) end, true, 150),
                playout_scanner ! {library_roots, []},
                ?assertEqual([], gen_server:call(playout_scanner, catalog, 500)),
                receive {catalog, [_ | _]} -> ?assert(false) after 1400 -> ok end,
                ?assertEqual([], playout_scanner:catalog())
            end)
        after
            os:putenv("PATH", Path),
            file:del_dir_r(Dir)
        end
    end}.

cache_timestamp_and_retry_test() ->
    Dir = playout_test_helpers:tmpdir("stat"),
    File = filename:join(Dir, "tone.flac"),
    try
        ok = playout_test_helpers:make_flac(File, "Artist", "Original"),
        {ok, Info} = file:read_file_info(File, [{time, posix}]),
        %% Deterministic stat fixtures for equal size and modification time.
        %% A time in the future also covers clock skew on remote mounts.
        Old = Info#file_info{ctime = 10, mtime = 10},
        Recent = Old#file_info{ctime = erlang:system_time(second) + 10},
        {#{title := "Original"}, Unstable} = playout_tag_cache:lookup(File, Recent, #{}, #{}),
        ?assertEqual(#{}, Unstable),
        {_, Cache} = playout_tag_cache:lookup(File, Old, #{}, #{}),
        ok = file:write_file(File, <<"partial file">>),
        New = Old#file_info{ctime = 11},
        ?assertEqual({#{}, #{}}, playout_tag_cache:lookup(File, New, Cache, #{})),
        ok = file:delete(File),
        ok = playout_test_helpers:make_flac(File, "Artist", "Replaced"),
        {#{title := "Replaced"}, Retried} = playout_tag_cache:lookup(File, New, Cache, #{}),
        ?assertNotEqual(Cache, Retried)
    after
        file:del_dir_r(Dir)
    end.
