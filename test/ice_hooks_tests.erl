%%% max-listener-duration and the on-connect / on-disconnect hooks.
-module(ice_hooks_tests).

-include_lib("eunit/include/eunit.hrl").

max_duration_test() ->
    M = [{'mount-name', "/live"}, {'max-listener-duration', "1"}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, L} = ice_test_helpers:listen(<<"/live">>),
        %% Still connected at 600 ms, closed by ~1 s.
        timer:sleep(600),
        ?assertEqual(pong, ice_mount:ping(<<"/live">>)),
        ?assertEqual({error, closed}, gen_tcp:recv(L, 0, 3000)),
        %% The socket closes first; the unsubscribe lands right after.
        ice_test_helpers:await(fun() -> ice_stats:get(listeners) end, 0, 50),
        gen_tcp:close(S)
    end).

hooks_test() ->
    Out = ice_test_helpers:tmpfile("hooks"),
    Hook = fun(Name) -> "/bin/sh -c 'echo " ++ Name ++ " >> " ++ Out ++ "'" end,
    M = [{'mount-name', "/live"}, {'on-connect', Hook("up")}, {'on-disconnect', Hook("down")}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        ?assertEqual(ok, await_file_contains(Out, <<"up">>, 50)),
        gen_tcp:close(S),
        ?assertEqual(ok, await_file_contains(Out, <<"down">>, 50))
    end).

hook_does_not_block_test() ->
    %% A hook that never exits must not delay the source's 200.
    Hook = "/bin/sh -c 'sleep 30'",
    M = [{'mount-name', "/live"}, {'on-connect', Hook}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        T0 = erlang:monotonic_time(millisecond),
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        Elapsed = erlang:monotonic_time(millisecond) - T0,
        ?assert(Elapsed < 2000),
        ?assertEqual(pong, ice_mount:ping(<<"/live">>)),
        gen_tcp:close(S)
    end).

hook_gets_mount_argument_test() ->
    Out = ice_test_helpers:tmpfile("hookarg"),
    Hook = "/bin/sh -c 'echo \"$1\" >> " ++ Out ++ "' x",
    M = [{'mount-name', "/live"}, {'on-connect', Hook}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        ok = await_file_contains(Out, <<"/live">>, 50),
        gen_tcp:close(S)
    end).

await_file_contains(_Path, _Need, 0) -> {error, timeout};
await_file_contains(Path, Need, Tries) ->
    case file:read_file(Path) of
        {ok, Bin} ->
            case binary:match(Bin, Need) of
                nomatch -> receive after 100 -> await_file_contains(Path, Need, Tries - 1) end;
                _ -> ok
            end;
        _ -> receive after 100 -> await_file_contains(Path, Need, Tries - 1) end
    end.

playlist_log_test() ->
    ice_test_helpers:with_station([{'source-password', "pw"}, {playlistlog, "playlist.log"}], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, _L} = ice_test_helpers:listen(<<"/live">>),
        ok = ice_mount:set_title(<<"/live">>, <<"Song A">>),
        ok = ice_mount:set_title(<<"/live">>, <<"Song B">>),
        timer:sleep(200),
        {ok, Bin} = file:read_file(filename:join(ice_test_helpers:logdir(), "playlist.log")),
        Lines = [L || L <- binary:split(Bin, <<"\n">>, [global, trim_all]), L =/= <<>>],
        ?assertMatch([<<_/binary>>, <<_/binary>>], Lines),
        [L1, L2] = Lines,
        %% CLF date | mount | listeners | metadata
        ?assertNotEqual(nomatch, binary:match(L1, <<"|/live|1|Song A">>)),
        ?assertNotEqual(nomatch, binary:match(L2, <<"|/live|1|Song B">>)),
        gen_tcp:close(S)
    end).
