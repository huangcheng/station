-module(playout_source_tests).

-include_lib("eunit/include/eunit.hrl").

%% playout is a real source client: the mount comes up on the station,
%% a listener receives MP3 with playout's ice-name, and the track title
%% reaches the mount through /admin/metadata.
mount_hears_playout() ->
    ice_test_helpers:with_station([{'source-password', "pw"}, {'admin-password', "pw"}], fun() ->
        Dir = playout_test_helpers:tmpdir("live"),
        ok = playout_test_helpers:make_flac(filename:join(Dir, "song.flac"), "Artist", "Song One"),
        ok = playout_test_helpers:with_playout(Dir, fun() ->
            ok = playout_test_helpers:await_mount(),
            ?assert(is_pid(ice_mount:whereis_mount(<<"/playout">>))),
            %% the ice-name is PLAYOUT_NAME's value, not a default
            ?assertEqual(<<"playout test">>, ice_stats:get({source, <<"/playout">>}, <<"ice-name">>)),
            ok = playout_test_helpers:await_title(<<"Song One">>),
            {ok, L} = ice_test_helpers:listen(<<"/playout">>),
            %% Read for a couple of seconds: the stream is real-time, so
            %% bytes arrive a few frames at a time.
            Mp3 = collect(L, <<>>, erlang:monotonic_time(millisecond) + 2500),
            %% The station's burst is trimmed by byte count, so a listener
            %% can join mid-frame; a player resyncs on the next frame. Check
            %% that real MP3 frames are in there, not that byte 0 is a sync.
            ?assert(byte_size(Mp3) > 10000),
            ?assert(has_mp3_frame(Mp3)),
            gen_tcp:close(L)
        end)
    end).

skip_moves_to_next_track() ->
    ice_test_helpers:with_station([{'source-password', "pw"}, {'admin-password', "pw"}], fun() ->
        Dir = playout_test_helpers:tmpdir("skip"),
        [ok = playout_test_helpers:make_flac(filename:join(Dir, "t" ++ integer_to_list(N) ++ ".flac"), "A", "T" ++ integer_to_list(N))
         || N <- [1, 2, 3]],
        ok = playout_test_helpers:with_playout(Dir, fun() ->
            ok = playout_test_helpers:await_title(<<"T1">>),
            {ok, _} = playout_test_helpers:api_post("/skip"),
            ok = playout_test_helpers:await_title(<<"T2">>),
            %% /now agrees with what the station says is playing (a
            %% 3 s track may already have moved on, so compare, don't fix).
            {ok, Now} = playout_test_helpers:api_get("/now"),
            Station = ice_stats:get({source, <<"/playout">>}, <<"title">>),
            ?assertNotEqual(nomatch, binary:match(Now, Station))
        end)
    end).

source_test_() ->
    [{timeout, 30, {"mount hears playout", fun mount_hears_playout/0}},
     {timeout, 30, {"skip moves to the next track", fun skip_moves_to_next_track/0}}].

%% Read from a live stream until a deadline, since data keeps coming.
collect(Socket, Acc, Until) ->
    Left = Until - erlang:monotonic_time(millisecond),
    case Left > 0 of
        true ->
            case gen_tcp:recv(Socket, 0, Left) of
                {ok, B} -> collect(Socket, <<Acc/binary, B/binary>>, Until);
                _ -> Acc
            end;
        false -> Acc
    end.

%% An MP3 frame sync: 0xFF followed by 0xE0+ (the three sync bits and a
%% non-reserved version/layer), anywhere in the first kilobyte.
has_mp3_frame(<<>>) -> false;
has_mp3_frame(<<255, B, _/binary>>) when B >= 224 -> true;
has_mp3_frame(<<_, Rest/binary>>) -> has_mp3_frame(Rest).
