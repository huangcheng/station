-module(program_scanner_tests).

-include_lib("eunit/include/eunit.hrl").

scan_finds_files_and_zip_members_test() ->
    Dir = program_test_helpers:tmpdir("scan"),
    ok = program_test_helpers:make_flac(filename:join(Dir, "a.flac"), "Artist", "A"),
    ok = program_test_helpers:make_zip(filename:join(Dir, "album.zip"),
                                       [{"one.flac", "Artist", "One"}, {"two.flac", "Artist", "Two"}]),
    ok = file:make_dir(filename:join(Dir, "nested")),
    ok = program_test_helpers:make_flac(filename:join(Dir, "nested/b.flac"), "Artist", "B"),
    Cat = program_scanner:scan(Dir),
    Refs = [maps:get(ref, T) || T <- Cat],
    ?assertEqual([2, 2], [length([R || R <- Refs, string:str(R, "zip:") =:= 1]),
                          length([R || R <- Refs, string:str(R, "zip:") =:= 0])]),
    %% Files carry their title tag; zip members their stem until decoded.
    ?assertEqual(["A", "B", "one", "two"], [maps:get(title, T) || T <- Cat]),
    ?assertEqual([file, file, zip_member, zip_member], [maps:get(kind, T) || T <- Cat]).

missing_directory_is_empty_not_fatal_test() ->
    ?assertEqual([], program_scanner:scan("/nonexistent/program-test-dir")).

zip_that_is_not_an_archive_is_skipped_test() ->
    Dir = program_test_helpers:tmpdir("badzip"),
    ok = filelib:ensure_dir(filename:join(Dir, "x.zip")),
    ok = file:write_file(filename:join(Dir, "x.zip"), <<"this is not a zip">>),
    ok = program_test_helpers:make_flac(filename:join(Dir, "ok.flac"), "A", "Ok"),
    %% The title comes from the file's tag.
    ?assertMatch([#{title := "Ok"}], program_scanner:scan(Dir)).
