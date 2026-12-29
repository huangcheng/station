-module(playout_queue_tests).

-include_lib("eunit/include/eunit.hrl").

track(N) -> #{ref => "r" ++ integer_to_list(N), title => "t" ++ integer_to_list(N), kind => file}.
next_title() -> {ok, T} = playout_queue:next(), maps:get(title, T).

queue_is_sorted_and_exhausts_test() ->
    {ok, _} = start(),
    ok = playout_queue:set_catalog([track(3), track(1), track(2)]),
    ?assertEqual("t1", next_title()),
    ?assertEqual("t2", next_title()),
    ?assertEqual("t3", next_title()),
    %% Exhausted: the catalog plays again from the start.
    ?assertEqual("t1", next_title()),
    stop().

shuffle_plays_everything_before_repeating_test() ->
    application:set_env(playout, order, shuffle),
    {ok, _} = start(),
    ok = playout_queue:set_catalog([track(N) || N <- lists:seq(1, 12)]),
    Played = [next_title() || _ <- lists:seq(1, 12)],
    ?assertEqual(lists:sort(["t" ++ integer_to_list(N) || N <- lists:seq(1, 12)]), lists:sort(Played)),
    ?assertNotEqual(lists:sort(Played), Played),
    stop(),
    application:set_env(playout, order, sorted).

new_files_append_to_the_queue_test() ->
    {ok, _} = start(),
    ok = playout_queue:set_catalog([track(1), track(2)]),
    ?assertEqual("t1", next_title()),
    %% A file arrives before the queue runs out: it plays after what is queued.
    ok = playout_queue:set_catalog([track(1), track(2), track(3)]),
    ?assertEqual("t2", next_title()),
    ?assertEqual("t3", next_title()),
    stop().

start() ->
    playout_queue:start_link().
stop() ->
    gen_server:stop(playout_queue).

%% since_ms is milliseconds. It was computed in native time units, so a
%% track that began a moment ago read as many thousands of minutes old.
since_ms_is_milliseconds_test() ->
    {ok, Q} = playout_queue:start_link(),
    ok = playout_queue:set_catalog(Q, [#{ref => "/x.flac", title => "X", kind => file}]),
    {ok, _} = gen_server:call(Q, next),
    #{since_ms := Ms} = playout_queue:now(Q),
    ?assert(Ms < 1000),
    gen_server:stop(Q).

playlist_change_keeps_current_and_replaces_pending_test() ->
    {ok, Q} = start(),
    try
        ok = playout_queue:set_catalog([track(1), track(2)]),
        ?assertEqual("t1", next_title()),
        New = [track(3), track(4)],
        ok = playout_queue:set_playlist(Q, sorted, New),
        ?assertMatch(#{title := "t1"}, playout_queue:now(Q)),
        ?assertEqual("t3", next_title()),
        ok = playout_queue:set_playlist(Q, sorted, New),
        ?assertEqual("t4", next_title()),
        ?assertEqual("t3", next_title())
    after
        stop()
    end.
