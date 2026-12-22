%%% Mount ring buffer, burst, fan-out and occupancy.
-module(ice_mount_tests).

-include_lib("eunit/include/eunit.hrl").

ring_and_burst_test() ->
    ice_test_helpers:with_station([{'burst-size', "8"}], fun() ->
        {ok, Pid} = ice_mount:attach(<<"/a">>, self(), #{}),
        ?assert(is_pid(Pid)),
        [ok = ice_mount:push(<<"/a">>, <<N>>) || N <- lists:seq(1, 12)],
        {ok, _, Burst, _} = ice_mount:subscribe(<<"/a">>, self()),
        ?assertEqual(<<5, 6, 7, 8, 9, 10, 11, 12>>, Burst),
        ok = ice_mount:push(<<"/a">>, <<13>>),
        receive {audio, <<13>>} -> ok after 1000 -> error(no_fanout) end
    end).

occupied_test() ->
    ice_test_helpers:with_station([], fun() ->
        ?assertMatch({ok, _}, ice_mount:attach(<<"/a">>, self(), #{})),
        ?assertEqual({error, mount_in_use}, ice_mount:attach(<<"/a">>, self(), #{}))
    end).

burst_ge_queue_test() ->
    ice_test_helpers:with_station([{'burst-size', "100"}, {'queue-size', "50"}], fun() ->
        ?assertEqual(101, maps:get(queue_size, ice_config:get(limits))),
        {ok, Bin} = file:read_file(filename:join(ice_test_helpers:logdir(), "error.log")),
        ?assertNotEqual(nomatch, binary:match(Bin, <<"queue-size">>))
    end).

detach_notifies_subscribers_test() ->
    ice_test_helpers:with_station([], fun() ->
        {ok, _} = ice_mount:attach(<<"/a">>, self(), #{}),
        {ok, _, _, _} = ice_mount:subscribe(<<"/a">>, self()),
        ok = ice_mount:detach(<<"/a">>),
        %% No fallback configured: subscribers learn the mount is gone.
        receive {mount_fallback, <<"/a">>, none} -> ok after 1000 -> error(no_notify) end
    end).

unsubscribe_test() ->
    ice_test_helpers:with_station([], fun() ->
        {ok, _} = ice_mount:attach(<<"/a">>, self(), #{}),
        {ok, _, _, _} = ice_mount:subscribe(<<"/a">>, self(), <<"10.0.0.1">>, <<"agent/1">>, <<"n1">>),
        %% {Id, Peer, Agent, ConnectedSeconds}
        ?assertMatch([{1, <<"10.0.0.1">>, <<"agent/1">>, _}], ice_mount:listeners(<<"/a">>)),
        ok = ice_mount:unsubscribe(<<"/a">>, self()),
        ?assertEqual([], ice_mount:listeners(<<"/a">>))
    end).

title_updates_subscribers_test() ->
    ice_test_helpers:with_station([], fun() ->
        {ok, _} = ice_mount:attach(<<"/a">>, self(), #{}),
        {ok, _, _, _} = ice_mount:subscribe(<<"/a">>, self()),
        ok = ice_mount:set_title(<<"/a">>, <<"New">>),
        receive {title, <<"New">>} -> ok after 1000 -> error(no_title) end,
        ?assertEqual(<<"New">>, ice_stats:get({source, <<"/a">>}, <<"title">>))
    end).
