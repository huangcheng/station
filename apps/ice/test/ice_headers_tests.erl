%%% Custom HTTP headers, intro files, dump files: the docs' <http-headers>,
%%% <intro> and <dump-file> mount settings.
-module(ice_headers_tests).

-include_lib("eunit/include/eunit.hrl").

global_headers_test() ->
    H = [{header, [{name, "Access-Control-Allow-Origin"}, {value, "*"}]},
         {header, [{name, "X-Robots-Tag"}, {value, "index"}, {status, "404"}]}],
    ice_test_helpers:with_station([{'http-headers', H}], fun() ->
        {ok, Nf} = ice_test_helpers:get_body("/none"),
        ?assertMatch(<<"HTTP/1.0 404", _/binary>>, Nf),
        ?assertNotEqual(nomatch, binary:match(Nf, <<"Access-Control-Allow-Origin: *">>)),
        ?assertNotEqual(nomatch, binary:match(Nf, <<"X-Robots-Tag: index">>)),
        {ok, Ok} = ice_test_helpers:get_body("/status.xsl"),
        ?assertNotEqual(nomatch, binary:match(Ok, <<"Access-Control-Allow-Origin: *">>)),
        ?assertEqual(nomatch, binary:match(Ok, <<"X-Robots-Tag">>))
    end).

mount_headers_only_on_stream_test() ->
    H = [{header, [{name, "X-Mount"}, {value, "yes"}]}],
    M = [{'mount-name', "/live"}, {'http-headers', H}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, L} = ice_test_helpers:connect(),
        ok = gen_tcp:send(L, "GET /live HTTP/1.1\r\n\r\n"),
        {ok, Head} = gen_tcp:recv(L, 0, 2000),
        ?assertNotEqual(nomatch, binary:match(Head, <<"X-Mount: yes">>)),
        gen_tcp:close(L),
        {ok, Nf} = ice_test_helpers:get_body("/none"),
        ?assertEqual(nomatch, binary:match(Nf, <<"X-Mount">>))
    end).

intro_test() ->
    M = [{'mount-name', "/live"}, {intro, "intro.mp3"}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M},
                                   {web_files, [{"intro.mp3", <<"INTRO">>}]}], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        ok = gen_tcp:send(S, <<"BODY">>),
        ice_test_helpers:await(fun() -> ice_stats:get({bytes_read, <<"/live">>}) end, 4, 100),
        {ok, L} = ice_test_helpers:listen(<<"/live">>),
        %% The intro goes out first, then the live stream (no burst).
        {ok, First} = recv_at_least(L, 9, 3000),
        ?assertEqual(<<"INTROBODY">>, First),
        gen_tcp:close(L),
        gen_tcp:close(S)
    end).

dump_file_test() ->
    Dump = ice_test_helpers:tmpfile("dump"),
    M = [{'mount-name', "/live"}, {'dump-file', Dump}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        ok = gen_tcp:send(S, <<"DUMPED">>),
        ice_test_helpers:await(fun() -> file:read_file(Dump) end, {ok, <<"DUMPED">>}, 100),
        ?assertEqual({ok, <<"DUMPED">>}, file:read_file(Dump)),
        gen_tcp:close(S)
    end).

dump_file_strftime_test() ->
    Dump = filename:join([ice_test_helpers:tmpfile("d"), "%F-dump.bin"]),
    M = [{'mount-name', "/live"}, {'dump-file', Dump}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        ok = gen_tcp:send(S, <<"X">>),
        timer:sleep(300),
        {{Y, Mo, D}, _} = calendar:local_time(),
        Expected = lists:flatten(io_lib:format("~4..0B-~2..0B-~2..0B", [Y, Mo, D])),
        Dir = filename:dirname(Dump),
        {ok, Files} = file:list_dir(Dir),
        ?assertNotEqual(false, lists:member(Expected ++ "-dump.bin", Files)),
        gen_tcp:close(S)
    end).

recv_at_least(L, N, Timeout) ->
    recv_at_least(L, N, Timeout, <<>>).

recv_at_least(_L, N, _T, Acc) when byte_size(Acc) >= N -> {ok, binary:part(Acc, 0, N)};
recv_at_least(L, N, T, Acc) ->
    case gen_tcp:recv(L, 0, T) of
        {ok, D} -> recv_at_least(L, N, T, <<Acc/binary, D/binary>>);
        E -> E
    end.
