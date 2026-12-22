-module(program_queue_tests).

-include_lib("eunit/include/eunit.hrl").

track(N) -> #{ref => "r" ++ integer_to_list(N), title => "t" ++ integer_to_list(N), kind => file}.
next_title() -> {ok, T} = program_queue:next(), maps:get(title, T).

queue_is_sorted_and_exhausts_test() ->
    {ok, _} = start(),
    ok = program_queue:set_catalog([track(3), track(1), track(2)]),
    ?assertEqual("t1", next_title()),
    ?assertEqual("t2", next_title()),
    ?assertEqual("t3", next_title()),
    %% Exhausted: the catalog plays again from the start.
    ?assertEqual("t1", next_title()),
    stop().

shuffle_plays_everything_before_repeating_test() ->
    application:set_env(program, order, shuffle),
    {ok, _} = start(),
    ok = program_queue:set_catalog([track(N) || N <- lists:seq(1, 12)]),
    Played = [next_title() || _ <- lists:seq(1, 12)],
    ?assertEqual(lists:sort(["t" ++ integer_to_list(N) || N <- lists:seq(1, 12)]), lists:sort(Played)),
    ?assertNotEqual(lists:sort(Played), Played),
    stop(),
    application:set_env(program, order, sorted).

new_files_append_to_the_queue_test() ->
    {ok, _} = start(),
    ok = program_queue:set_catalog([track(1), track(2)]),
    ?assertEqual("t1", next_title()),
    %% A file arrives before the queue runs out: it plays after what is queued.
    ok = program_queue:set_catalog([track(1), track(2), track(3)]),
    ?assertEqual("t2", next_title()),
    ?assertEqual("t3", next_title()),
    stop().

start() ->
    program_queue:start_link().
stop() ->
    gen_server:stop(program_queue).
