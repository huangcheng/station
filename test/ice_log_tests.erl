%%% File logging: three logs, level filtering, size-based rotation.
-module(ice_log_tests).

-include_lib("eunit/include/eunit.hrl").

log_test() ->
    ice_test_helpers:with_station([], fun() ->
        ice_log:info("hello ~p", [1]),
        {ok, Bin} = file:read_file(filename:join([ice_test_helpers:logdir(), "error.log"])),
        ?assertNotEqual(nomatch, binary:match(Bin, <<"hello 1">>))
    end).

level_filter_test() ->
    ice_test_helpers:with_station([{loglevel, "2"}], fun() ->
        ice_log:info("noisy", []),
        ice_log:warning("careful", []),
        {ok, Bin} = file:read_file(filename:join([ice_test_helpers:logdir(), "error.log"])),
        ?assertEqual(nomatch, binary:match(Bin, <<"noisy">>)),
        ?assertNotEqual(nomatch, binary:match(Bin, <<"careful">>))
    end).

access_log_test() ->
    ice_test_helpers:with_station([], fun() ->
        ice_log:access("GET /x 200", []),
        {ok, Bin} = file:read_file(filename:join([ice_test_helpers:logdir(), "access.log"])),
        ?assertNotEqual(nomatch, binary:match(Bin, <<"GET /x 200">>))
    end).

rotation_test() ->
    %% 1 KB cap. Rotation happens after the write that crosses it, so the
    %% second line still lands in the old file; the third opens a fresh one.
    ice_test_helpers:with_station([{logsize, "1"}], fun() ->
        ice_log:info("~s", [binary:copy(<<"x">>, 600)]),
        ice_log:info("~s", [binary:copy(<<"y">>, 600)]),
        ice_log:info("third", []),
        Dir = ice_test_helpers:logdir(),
        {ok, Old} = file:read_file(filename:join(Dir, "error.log.old")),
        ?assertNotEqual(nomatch, binary:match(Old, <<"xxx">>)),
        ?assertNotEqual(nomatch, binary:match(Old, <<"yyy">>)),
        {ok, Cur} = file:read_file(filename:join(Dir, "error.log")),
        ?assertNotEqual(nomatch, binary:match(Cur, <<"third">>)),
        ?assertEqual(nomatch, binary:match(Cur, <<"xxx">>))
    end).
