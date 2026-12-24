-module(playout_audio_tests).

-include_lib("eunit/include/eunit.hrl").

%% The pipeline runs in real time: a one-second track takes a second.
audio_test_() ->
    [{timeout, 20, {"encoder emits MP3 frames", fun encoder_emits_mp3_frames/0}},
     {timeout, 20, {"silence when idle", fun silence_when_idle/0}}].

%% A one-second FLAC through the decoder and the continuous encoder
%% comes out as MP3 frames, with no Xing header so a listener can join
%% at any frame.
encoder_emits_mp3_frames() ->
    {ok, _} = playout_encoder:start_link(),
    ok = playout_encoder:subscribe(self()),
    Dir = playout_test_helpers:tmpdir("enc"),
    Path = filename:join(Dir, "t.flac"),
    ok = playout_test_helpers:make_flac(Path, "Artist", "T"),
    {ok, _} = playout_decoder:start_link(#{ref => Path, title => "T", kind => file}),
    Mp3 = collect_mp3(6000),
    ?assert(byte_size(Mp3) > 10000),
    %% The encoder's output starts on a frame (0xFF then 0xE0+).
    ?assertMatch(<<255, B, _/binary>> when B >= 224, Mp3),
    ?assertEqual(nomatch, binary:match(Mp3, <<"Xing">>)),
    %% The track may have ended already; the harness cleans up either way.
    gen_server:stop(playout_encoder).

%% With no decoder the encoder is fed silence so a mount stays up.
silence_when_idle() ->
    {ok, _} = playout_encoder:start_link(),
    ok = playout_encoder:subscribe(self()),
    Mp3 = collect_mp3(1500),
    ?assert(byte_size(Mp3) > 1000),
    gen_server:stop(playout_encoder).

collect_mp3(Wait) -> collect_mp3(<<>>, erlang:monotonic_time(millisecond) + Wait).
collect_mp3(Acc, Until) ->
    receive
        {mp3, B} -> collect_mp3(<<Acc/binary, B/binary>>, Until)
    after max(0, Until - erlang:monotonic_time(millisecond)) -> Acc
    end.

%% One ffprobe per track reads every tag the library index needs.
tags_test() ->
    Dir = playout_test_helpers:tmpdir("tags"),
    Path = filename:join(Dir, "t.flac"),
    ok = playout_test_helpers:make_flac(Path, "A", "T",
                                        [{"album", "B"}, {"genre", "G"}, {"track", "3"}]),
    ?assertMatch(#{title := "T", artist := "A", album := "B", genre := "G", track_no := 3},
                 playout_audio:tags(Path)).

%% A file with no tags at all yields undefined fields, never a crash.
tags_absent_test() ->
    Dir = playout_test_helpers:tmpdir("tags-none"),
    Path = filename:join(Dir, "t.flac"),
    ok = playout_test_helpers:make_flac(Path, "", "", []),
    Tags = playout_audio:tags(Path),
    ?assertEqual(undefined, maps:get(album, Tags)),
    ?assertEqual(undefined, maps:get(track_no, Tags)).
