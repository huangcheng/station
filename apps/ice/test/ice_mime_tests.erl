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
    ?assertEqual(<<"application/octet-stream">>, ice_mime:type(File, <<"/web/x.unknown">>)),
    ?assertEqual(<<"application/octet-stream">>, ice_mime:type(<<"/no/such/file">>, <<"/web/x.html">>)).

comments_skipped() ->
    File = write(<<"# only a comment\n\n   \ntext/plain txt\n">>),
    ?assertEqual(<<"text/plain">>, ice_mime:type(File, <<"/web/a.txt">>)).

write(Body) ->
    Path = filename:join(os:getenv("TMPDIR", "/tmp"), "station-mime-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = file:write_file(Path, Body),
    Path.

%% A file served from webroot takes its type from the configured
%% mime-types file; without one, the station's own map answers.
web_uses_the_file_test() ->
    File = write(<<"audio/x-flac flac\n">>),
    Web = filename:join(os:getenv("TMPDIR", "/tmp"), "station-mime-web-" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = filelib:ensure_dir(filename:join(Web, "x")),
    ok = file:write_file(filename:join(Web, "a.flac"), <<"x">>),
    ok = file:write_file(filename:join(Web, "b.css"), <<"x">>),
    Cfg = ice_test_helpers:write_config([{paths, [{'mime-types', File}, {webroot, Web}]}]),
    try
        {ok, _} = ice_config:load(Cfg),
        ?assertEqual(<<"audio/x-flac">>, ice_web:mime(<<"/a.flac">>)),
        ?assertEqual(<<"text/css">>, ice_web:mime(<<"/b.css">>))
    after
        file:del_dir(Web)
    end.
