%%% The mime-types file, as Icecast's fserve.c reads it: lines of
%%% "type ext1 ext2 ...", a # starts a comment.
-module(ice_mime_tests).

-include_lib("eunit/include/eunit.hrl").

mime_test_() ->
    [{timeout, 10, {"extensions map to types", fun extension_types/0}},
     {timeout, 10, {"an unknown extension and a missing file are octet-stream", fun unknown_and_missing/0}},
     {timeout, 10, {"comments and blank lines are skipped", fun comments_skipped/0}}].

extension_types() ->
    File = write(<<"audio/mpeg mp3 mpga\n# a comment\ntext/html html htm\n">>),
    ?assertEqual(<<"audio/mpeg">>, ice_mime:type(File, <<"/web/x.mp3">>)),
    ?assertEqual(<<"audio/mpeg">>, ice_mime:type(File, <<"/web/x.MPGA">>)),
    ?assertEqual(<<"text/html">>, ice_mime:type(File, <<"/web/x.htm">>)).

unknown_and_missing() ->
    File = write(<<"text/html html\n">>),
    %% a miss and a missing file are "no answer": the caller falls back
    ?assertEqual(undefined, ice_mime:type(File, <<"/web/x.unknown">>)),
    ?assertEqual(undefined, ice_mime:type(<<"/no/such/file">>, <<"/web/x.html">>)).

comments_skipped() ->
    File = write(<<"# only a comment\n\n   \ntext/plain txt\n">>),
    ?assertEqual(<<"text/plain">>, ice_mime:type(File, <<"/web/a.txt">>)).

write(Body) ->
    Path = filename:join(os:getenv("TMPDIR", "/tmp"), "station-mime-" ++ os:getpid() ++ "-" ++ integer_to_list(erlang:unique_integer([positive, monotonic]))),
    ok = file:write_file(Path, Body),
    Path.

%% A file served from webroot takes its type from the configured
%% mime-types file; without one, the station's own map answers.
web_uses_the_file_test() ->
    File = write(<<"audio/x-flac flac\n">>),
    Web = filename:join(os:getenv("TMPDIR", "/tmp"), "station-mime-web-" ++ os:getpid() ++ "-" ++ integer_to_list(erlang:unique_integer([positive, monotonic]))),
    ok = filelib:ensure_dir(filename:join(Web, "x")),
    ok = file:write_file(filename:join(Web, "a.flac"), <<"x">>),
    ok = file:write_file(filename:join(Web, "b.css"), <<"x">>),
    Cfg = ice_test_helpers:write_config([{paths, [{'mime-types', File}, {webroot, Web}]}]),
    try
        {ok, _} = ice_config:load(Cfg),
        ?assertEqual(<<"audio/x-flac">>, ice_web:mime(<<"/a.flac">>)),
        ?assertEqual(<<"text/css">>, ice_web:mime(<<"/b.css">>))
    after
        _ = file:del_dir_r(Web),
        _ = file:delete(File)
    end.

%% An extension the file maps to octet-stream keeps that answer, rather
%% than the built-in type: mapping an extension to octet-stream is a
%% common way to force a download. The fallback is for a miss alone.
explicit_octet_stream_wins_test() ->
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"), "station-mime-" ++ os:getpid() ++ "-" ++ integer_to_list(erlang:unique_integer([positive, monotonic]))),
    ok = filelib:ensure_dir(filename:join(Dir, "x")),
    File = filename:join(Dir, "mime.types"),
    ok = file:write_file(File, <<"application/octet-stream mp3\n">>),
    Cfg = ice_test_helpers:write_config([{paths, [{'mime-types', File}]}]),
    try
        {ok, _} = ice_config:load(Cfg),
        ?assertEqual(<<"application/octet-stream">>, ice_web:mime(<<"/a.mp3">>)),
        %% a miss still falls back to the built-in types
        ?assertEqual(<<"text/css">>, ice_web:mime(<<"/a.css">>))
    after
        _ = file:delete(File),
        _ = file:del_dir(Dir)
    end.

%% A file with no extension has no type in the file: octet-stream, not a
%% crash. Reachable from serve_file for any file under webroot.
extensionless_file_test() ->
    File = write("audio/mpeg mp3\n"),
    ?assertEqual(undefined, ice_mime:type(File, "README")),
    ?assertEqual(undefined, ice_mime:type(File, "/v1.0/README")),
    ?assertEqual(<<"audio/mpeg">>, ice_mime:type(File, "a.MP3")).

%% Real mime.types files use tabs and CRLF, as Apache's does.
tabs_and_crlf_test() ->
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"), "station-mime-" ++ os:getpid() ++ "-" ++ integer_to_list(erlang:unique_integer([positive, monotonic]))),
    ok = filelib:ensure_dir(filename:join(Dir, "x")),
    File = filename:join(Dir, "mime.types"),
    ok = file:write_file(File, <<"audio/mpeg\tmp3\r\naudio/ogg\r oga\r\n">>),
    try
        ?assertEqual(<<"audio/mpeg">>, ice_mime:type(File, "a.mp3")),
        ?assertEqual(<<"audio/ogg">>, ice_mime:type(File, "a.oga"))
    after
        file:delete(File),
        file:del_dir(Dir)
    end.
