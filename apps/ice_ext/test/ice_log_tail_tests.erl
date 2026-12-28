%%% A bounded, safe tail of a text log: the newest lines first, filtered,
%%% with bytes that are not UTF-8 replaced rather than the whole read
%%% failed. Reads the end of the file, never all of it.
-module(ice_log_tail_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("kernel/include/file.hrl").

log_tail_test_() ->
    [{timeout, 10, {"the newest lines first, filtered by text", fun newest_first_filtered/0}},
     {timeout, 10, {"a level filter keeps only that level", fun level_filter/0}},
     {timeout, 10, {"a line that is not UTF-8 comes back replaced, and the read succeeds", fun bad_bytes_are_replaced/0}},
     {timeout, 10, {"a huge log is read by its tail, never whole", fun huge_log_is_tailed/0}},
     {timeout, 10, {"a missing file is an empty list", fun missing_file_is_empty/0}}].

newest_first_filtered() ->
    with_log(<<"[2026-12-24  10:00:00] INFO a: first\n"
               "[2026-12-24  10:00:01] WARN a: second\n"
               "[2026-12-24  10:00:02] INFO b: third\n">>, fun(Path) ->
        Rows = ice_log_tail:read(Path, #{q => <<"a:">>, limit => 100}),
        ?assertEqual([<<"[2026-12-24  10:00:01] WARN a: second">>, <<"[2026-12-24  10:00:00] INFO a: first">>],
                     [maps:get(text, R) || R <- Rows]),
        ?assertEqual(<<"WARN">>, maps:get(level, hd(Rows))),
        ?assertEqual(<<"[2026-12-24  10:00:01]">>, maps:get(at, hd(Rows)))
    end).

level_filter() ->
    with_log(<<"[2026-12-24  10:00:00] INFO one\n"
               "[2026-12-24  10:00:01] WARN two\n"
               "[2026-12-24  10:00:02] ERROR three\n">>, fun(Path) ->
        Rows = ice_log_tail:read(Path, #{level => <<"WARN">>, limit => 100}),
        ?assertEqual([<<"[2026-12-24  10:00:01] WARN two">>], [maps:get(text, R) || R <- Rows])
    end).

bad_bytes_are_replaced() ->
    with_log(<<"[2026-12-24  10:00:00] INFO ok\n", 255, 254, " broken\n">>, fun(Path) ->
        Rows = ice_log_tail:read(Path, #{}),
        ?assertEqual(2, length(Rows)),
        Bad = maps:get(text, hd(Rows)),
        ?assertNotEqual(nomatch, binary:match(Bad, <<16#EF, 16#BF, 16#BD>>))
    end).

huge_log_is_tailed() ->
    %% about 4 MB; the read opens the file and reads a bounded tail
    with_log(binary:copy(<<"[2026-12-24  10:00:00] INFO x\n">>, 200000), fun(Path) ->
        {ok, #file_info{size = Size}} = file:read_file_info(Path),
        ?assert(Size > 4000000),
        Rows = ice_log_tail:read(Path, #{limit => 50}),
        ?assertEqual(50, length(Rows))
    end).

missing_file_is_empty() ->
    ?assertEqual([], ice_log_tail:read("/no/such/log.file", #{})).

%% ---- helpers ----

with_log(Bytes, Fun) ->
    Path = filename:join(os:getenv("TMPDIR", "/tmp"), "log-tail-" ++ os:getpid() ++ "-" ++ integer_to_list(erlang:unique_integer([positive, monotonic]))),
    ok = file:write_file(Path, Bytes),
    try Fun(Path)
    after file:delete(Path)
    end.
