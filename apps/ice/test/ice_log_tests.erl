%%% File logging: three logs, level filtering, size-based rotation.
-module(ice_log_tests).

-include_lib("eunit/include/eunit.hrl").

-record(fd, {path :: file:filename(), handle :: file:fd() | undefined}).

%% A failed write must not crash the logger: a streaming server keeps
%% serving when its log cannot be written, and the logger must still be
%% alive to try the next line and to reopen. The failure is injected in
%% the logger's own process (the handle must be closed by its owner), so
%% this is a real write on a dead handle, as after an I/O error.
write_failure_does_not_kill_logger_test() ->
    ice_test_helpers:with_station([], fun() ->
        %% Close the access handle behind the logger's back, in its process.
        Close = fun(S) -> #fd{handle = H} = element(7, S), _ = file:close(H), S end,
        sys:replace_state(ice_log, Close),
        ice_log:access("a line that cannot be written"),
        timer:sleep(100),
        ?assert(is_process_alive(whereis(ice_log))),
        %% And it logs again once the handles are reopened.
        ice_log:reopen(),
        ice_log:access("a line after reopen"),
        timer:sleep(100),
        ?assert(is_process_alive(whereis(ice_log))),
        {ok, Bin} = file:read_file(filename:join(ice_test_helpers:logdir(), "access.log")),
        ?assertNotEqual(nomatch, binary:match(Bin, <<"a line after reopen">>))
    end).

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
