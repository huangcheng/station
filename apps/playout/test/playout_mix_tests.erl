-module(playout_mix_tests).

-include_lib("eunit/include/eunit.hrl").

frames(L, R, Count) -> binary:copy(<<L:16/little-signed, R:16/little-signed>>, Count).

overlap_test() ->
    A = frames(2000, -2000, 4410),
    B = frames(-2000, 2000, 4410),
    {A, S} = playout_mix:push(<<A/binary, A/binary>>, playout_mix:new(100)),
    <<First:3/binary, Rest/binary>> = B,
    {<<>>, S1} = playout_mix:push(First, playout_mix:boundary(S)),
    {Mix, S2} = playout_mix:push(<<Rest/binary, B/binary>>, S1),
    ?assertEqual(byte_size(A), byte_size(Mix)),
    ?assertEqual(frames(0, 0, 1), binary:part(Mix, 2204 * 4, 4)),
    ?assertEqual(frames(-2000, 2000, 1), binary:part(Mix, byte_size(A)-4, 4)),
    ?assertMatch({B, _}, playout_mix:flush(S2)),
    ?assertMatch({A, _}, playout_mix:push(A, playout_mix:new(0))).

%% Real continuous MP3 encoder. Opposite constant-amplitude sine waves
%% cancel at the middle of a linear fade and recover on either side.
encoder_overlap_test_() ->
    {timeout, 15, fun encoder_overlap/0}.

encoder_overlap() ->
    Dir = playout_test_helpers:tmpdir("mix"),
    Path = filename:join(Dir, "mix.mp3"),
    Previous = application:get_env(playout, crossfade_ms),
    application:set_env(playout, crossfade_ms, 400),
    try
        {ok, Pid} = playout_encoder:start_link(no_register),
        try capture(Pid, Path) after gen_server:stop(Pid) end
    after
        case Previous of
            {ok, V} -> application:set_env(playout, crossfade_ms, V);
            undefined -> application:unset_env(playout, crossfade_ms)
        end,
        file:delete(Path),
        file:del_dir(Dir)
    end.

capture(Pid, Path) ->
    playout_encoder:subscribe(Pid, self()),
    Tone = fun(Sign) ->
        << <<X:16/little-signed,X:16/little-signed>> || I <- lists:seq(0, 44099),
            X <- [round(Sign * 12000 * math:sin(2 * math:pi() * 440 * I / 44100))] >>
    end,
    playout_encoder:feeding(Pid, true),
    send_pcm(Pid, Tone(1)),
    playout_encoder:idle(Pid),
    playout_encoder:feeding(Pid, true),
    %% An active decoder may need longer than the 300 ms empty-queue
    %% grace period to deliver its first samples on Linux.
    ok = gen_server:call(Pid, ticks),
    timer:sleep(500),
    send_pcm(Pid, Tone(-1)),
    playout_encoder:idle(Pid),
    Bytes = collect(<<>>, erlang:monotonic_time(millisecond) + 2000),
    ?assert(is_process_alive(Pid)),
    ok = file:write_file(Path, Bytes),
    Port = open_port({spawn_executable, os:find_executable("ffmpeg")},
                     [binary, exit_status, {args, ["-loglevel", "error", "-i", Path,
                                                  "-f", "s16le", "-ar", "8000", "-ac", "1", "-"]}]),
    PCM = decoded(Port, <<>>),
    ?assert(rms(PCM, 550) > 4000),
    ?assert(rms(PCM, 805) < 2200),
    ?assert(rms(PCM, 1100) > 4000),
    ?assert(rms(PCM, 1550) > 4000).

send_pcm(_, <<>>) -> ok;
send_pcm(Pid, <<Block:4410/binary, Rest/binary>>) ->
    %% Send a burst as the live decoder does when reading ahead. A busy
    %% FFmpeg pipe must not shorten either track or move the fade point.
    playout_encoder:pcm(Pid, Block),
    send_pcm(Pid, Rest).

collect(Acc, Until) ->
    receive
        {mp3, Data} -> collect(<<Acc/binary, Data/binary>>, Until)
    after max(0, Until-erlang:monotonic_time(millisecond)) -> Acc
    end.

decoded(Port, Acc) ->
    receive
        {Port, {data, Chunk}} -> decoded(Port, <<Acc/binary, Chunk/binary>>);
        {Port, {exit_status, 0}} -> Acc
    after 5000 -> error(decode_timeout)
    end.

rms(Pcm, Start) ->
    Window = binary:part(Pcm, Start*16, 640),
    math:sqrt(lists:sum([X*X || <<X:16/little-signed>> <= Window])/320).
