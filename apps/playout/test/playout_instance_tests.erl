%%% One playout instance per playlist, each a SOURCE client on its own
%%% mount. The playlists arrive as {playlist_changed, Name, Refs} from
%%% the store; the instance plays them over the station's real wire.
-module(playout_instance_tests).

-include_lib("eunit/include/eunit.hrl").

%% Audio runs in real time and each test starts an ffmpeg per track, so
%% every test gets well over eunit's default five seconds.
instance_test_() ->
    [{timeout, 40, {"two instances, two mounts", fun two_instances_two_mounts/0}},
     {timeout, 40, {"delete stops only that mount", fun delete_stops_only_that_mount/0}},
     {timeout, 20, {"empty playlist does not mount", fun empty_playlist_does_not_mount/0}},
     {timeout, 40, {"current track finishes on replace", fun current_track_finishes_on_replace/0}},
     {timeout, 60, {"with PLAYOUT_DIR set, the single mount and a playlist's mount are both on air",
                    fun single_and_playlist_both_on_air/0}},
     {timeout, 40, {"skip through the bridge changes the track", fun skip_through_the_bridge_changes_the_track/0}},
     {timeout, 20, {"a slow catalog leaves the bridge running", fun slow_catalog_leaves_the_bridge_running/0}}].

%% Two playlists over distinct tracks: two mounts, each streaming, and
%% the two streams are not the same audio.
two_instances_two_mounts() ->
    with_playlists(fun(Port, Dir) ->
        {A, B} = two_dirs(Dir),
        ok = playout_instances:playlist_changed("alpha", sorted, A),
        ok = playout_instances:playlist_changed("beta", sorted, B),
        await_mounts(Port, ["/alpha", "/beta"]),
        SA = listen(Port, "/alpha"),
        SB = listen(Port, "/beta"),
        {BytesA, BytesB} = {drain(SA, 64 * 1024), drain(SB, 64 * 1024)},
        ?assert(byte_size(BytesA) > 32 * 1024),
        ?assert(byte_size(BytesB) > 32 * 1024),
        ?assertNotEqual(BytesA, BytesB),
        gen_tcp:close(SA),
        gen_tcp:close(SB)
    end).

%% Deleting a playlist closes its mount; the other keeps streaming.
delete_stops_only_that_mount() ->
    with_playlists(fun(Port, Dir) ->
        {A, B} = two_dirs(Dir),
        ok = playout_instances:playlist_changed("alpha", sorted, A),
        ok = playout_instances:playlist_changed("beta", sorted, B),
        await_mounts(Port, ["/alpha", "/beta"]),
        SA = listen(Port, "/alpha"),
        SB = listen(Port, "/beta"),
        _ = drain(SA, 16 * 1024),
        _ = drain(SB, 16 * 1024),
        ok = playout_instances:playlist_changed("alpha", sorted, []),
        %% alpha's listener is closed (or handed to a fallback; none here)
        ?assertMatch(closed, closed_or_drained(SA)),
        %% beta never noticed
        ?assert(byte_size(drain(SB, 16 * 1024)) > 8 * 1024),
        ?assertEqual(undefined, whereis_mount(Port, "/alpha")),
        ?assertNotEqual(undefined, whereis_mount(Port, "/beta")),
        gen_tcp:close(SB)
    end).

%% A playlist that matches nothing never mounts.
empty_playlist_does_not_mount() ->
    with_playlists(fun(Port, _Dir) ->
        ok = playout_instances:playlist_changed("nothing", sorted, []),
        ?assertEqual(undefined, whereis_mount(Port, "/nothing")),
        timer:sleep(300),
        ?assertEqual(undefined, whereis_mount(Port, "/nothing")),
        ?assertEqual([], playout_instances:which_children())
    end).

%% A replace lets the track playing now finish; the new tracks follow.
current_track_finishes_on_replace() ->
    with_playlists(fun(Port, Dir) ->
        {A, B} = two_dirs(Dir),
        ok = playout_instances:playlist_changed("one", sorted, A),
        await_mounts(Port, ["/one"]),
        {ok, S} = listen_raw(Port, "/one"),
        %% audio is flowing before the replace
        ?assert(byte_size(drain(S, 16 * 1024)) >= 16 * 1024),
        ok = playout_instances:playlist_changed("one", sorted, B),
        %% the connection is not dropped and audio keeps coming: the
        %% current track finishes, then the new tracks follow
        ?assert(byte_size(drain(S, 16 * 1024)) >= 16 * 1024),
        gen_tcp:close(S)
    end).

%% The production shape: PLAYOUT_DIR streams the single mount, and a
%% playlist streams its own beside it. The bridge used to start only
%% without PLAYOUT_DIR, so on a real host no playlist ever mounted.
single_and_playlist_both_on_air() ->
    with_playlists(fun(Port, Dir) ->
        {A, _} = two_dirs(Dir),
        ok = playout_instances:playlist_changed("beside", sorted, A),
        await_mounts(Port, ["/beside"]),
        ok = playout_test_helpers:await_mount(),
        ?assert(is_pid(ice_mount:whereis_mount(<<"/playout">>))),
        ?assert(is_pid(ice_mount:whereis_mount(<<"/beside">>))),
        ?assertEqual(["beside"], playout_instances:which_children())
    end, #{dir => "set"}).

%% ---- helpers ----

%% A station and playout in playlist mode: no PLAYOUT_DIR, so the
%% single instance stays idle and only the instances run.
with_playlists(Fun) ->
    with_playlists(Fun, #{}).

%% Extra is applied before playout boots: #{dir => "set"} gives the
%% production shape, where PLAYOUT_DIR streams the single mount beside
%% the playlists' mounts.
with_playlists(Fun, Extra) ->
    Dir = playout_test_helpers:tmpdir("playlists"),
    %% A port chosen up front: the station boots on it and the instances
    %% connect to it. ice_test_helpers:port() only reports a running
    %% station's port, which is 0 before the station is up.
    {ok, Port} = playout_test_helpers:free_port(),
    %% The station's credentials, the same ones the instances use.
    ice_test_helpers:with_station_on(Port, [{'source-password', "pw"}, {'admin-password', "pw"}], fun() ->
        %% Load first: the .app.src's defaults would override these otherwise.
        application:load(playout),
        Old = [{K, application:get_env(playout, K)} || K <- [dir, url, mount, password, admin_password, order, scan_ms]],
        Env0 = [{dir, undefined}, {url, "http://127.0.0.1:" ++ integer_to_list(Port)},
                {password, "pw"}, {admin_password, "pw"}, {order, sorted}, {scan_ms, 500}],
        %% the single mount, when the test asks for it, plays the same library
        Env = case maps:get(dir, Extra, undefined) of
                  "set" -> lists:keyreplace(dir, 1, Env0, {dir, Dir});
                  _ -> Env0
              end,
        [application:set_env(playout, K, V) || {K, V} <- Env],
        try
            {ok, _} = application:ensure_all_started(playout),
            %% the config hook's message: the scanner scans this root
            whereis(playout_scanner) ! {library_roots, [Dir]},
            Fun(Port, Dir)
        after
            application:stop(playout),
            [case Prev of {_, {ok, V}} -> application:set_env(playout, K, V); _ -> application:unset_env(playout, K) end
             || {K, Prev} <- Old]
        end
    end).

%% Two directories, one track each, with different titles: the audio
%% differs, so the streams differ.
two_dirs(Dir) ->
    A = filename:join(Dir, "a"), B = filename:join(Dir, "b"),
    %% different tones, so the two streams are different audio
    ok = playout_test_helpers:make_tone(filename:join(A, "01.flac"), "Artist A", "Track A", [], 440),
    ok = playout_test_helpers:make_tone(filename:join(B, "01.flac"), "Artist B", "Track B", [], 660),
    {[filename:join(A, "01.flac")], [filename:join(B, "01.flac")]}.

await_mounts(Port, Mounts) ->
    Dead = erlang:monotonic_time(millisecond) + 10000,
    await_mounts(Port, Mounts, Dead).

await_mounts(_Port, [], _Dead) -> ok;
await_mounts(Port, Mounts, Dead) ->
    case erlang:monotonic_time(millisecond) > Dead of
        true -> erlang:error({mounts_never_appeared, Mounts});
        false ->
            Left = [M || M <- Mounts, whereis_mount(Port, M) =:= undefined],
            case Left of
                [] -> ok;
                _ -> timer:sleep(100), await_mounts(Port, Left, Dead)
            end
    end.

%% The station's own registry: a mount exists when a source holds it.
whereis_mount(_Port, Mount) ->
    case ice_mount:whereis_mount(list_to_binary(Mount)) of
        undefined -> undefined;
        _ -> Mount
    end.

listen_raw(Port, Mount) ->
    {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {packet, raw}, {active, false}], 3000),
    ok = gen_tcp:send(S, ["GET ", Mount, " HTTP/1.0\r\n\r\n"]),
    {ok, S}.

listen(Port, Mount) ->
    {ok, S} = listen_raw(Port, Mount),
    S.

%% Read at least N bytes of audio (after the HTTP head), for up to 5 s.
drain(S, N) ->
    {Head, Body} = read_head(S, <<>>),
    drain(S, N, Head, Body, erlang:monotonic_time(millisecond) + 5000).

drain(_S, N, _Head, Body, _Dead) when byte_size(Body) >= N -> Body;
drain(S, N, Head, Body, Dead) ->
    case erlang:monotonic_time(millisecond) > Dead of
        true -> Body;
        false ->
            case gen_tcp:recv(S, 0, 1000) of
                {ok, Data} -> drain(S, N, Head, <<Body/binary, Data/binary>>, Dead);
                {error, _} -> Body
            end
    end.

%% The HTTP head ends at a blank line; the rest of that read is audio.
%% Bounded overall, as the core's helper is: a mount that never answers
%% must fail the test, not hold it until eunit's timeout.
read_head(S, Acc) -> read_head(S, Acc, erlang:monotonic_time(millisecond) + 5000).

read_head(S, Acc, Dead) ->
    Now = erlang:monotonic_time(millisecond),
    case binary:match(Acc, <<"\r\n\r\n">>) of
        nomatch when Now > Dead -> {<<>>, <<>>};
        nomatch ->
            case gen_tcp:recv(S, 0, 1000) of
                {ok, Data} -> read_head(S, <<Acc/binary, Data/binary>>, Dead);
                {error, _} -> {<<>>, <<>>}
            end;
        {Pos, 4} -> {binary:part(Acc, 0, Pos), binary:part(Acc, Pos + 4, byte_size(Acc) - Pos - 4)}
    end.

%% closed, or still sending (when a fallback took the listener over).
closed_or_drained(S) ->
    case gen_tcp:recv(S, 0, 3000) of
        {error, closed} -> closed;
        {ok, _} -> closed_or_drained(S);
        {error, timeout} -> timeout
    end.

%% The skip the console sends, through the bridge, exactly as the
%% station's API does: a plain message naming the ref that is playing.
%% The track must change. In production it returned 204 and did not.
skip_through_the_bridge_changes_the_track() ->
    with_playlists(fun(_Port, Dir) ->
        %% Production's library is Chinese-titled. The queue's ref is a list
        %% of codepoints; the station's API reads it back as a UTF-8 binary
        %% and makes a list of BYTES with binary_to_list/1. The two are not
        %% =:=, so the bridge's guard never matched and the skip was a no-op.
        %% Measured on the decoder itself: it must be told to stop.
        A = [filename:join(Dir, "a-雪.flac"), filename:join(Dir, "b-霜.flac")],
        ok = playout_test_helpers:make_flac(hd(A), "A", "One"),
        ok = playout_test_helpers:make_flac(lists:last(A), "A", "Two"),
        ok = playout_instances:playlist_changed("skipme", sorted, A),
        Ref0 = await_ref("skipme"),
        ?assert(lists:any(fun(C) -> C > 127 end, Ref0)),
        Decoder = the_decoder("skipme"),
        ?assert(is_pid(Decoder)),
        Mon = erlang:monitor(process, Decoder),
        Sent = binary_to_list(unicode:characters_to_binary(Ref0)),
        ?assertNotEqual(Ref0, Sent),
        Ref = make_ref(),
        whereis(playout_instances) ! {skip_track, self(), Sent, Ref},
        receive {skip_track, Ref, ok} -> ok after 2000 -> error(no_answer) end,
        %% the playing decoder is stopped now, not when its track would end
        receive
            {'DOWN', Mon, process, Decoder, Reason} -> ?assertEqual(normal, Reason)
        after 3000 -> error({skip_did_not_stop_the_decoder, Ref0})
        end
    end).

%% A library scan can outlast the bridge's catalog call. The bridge must
%% stay the same process and keep answering; a crash would drop every
%% playlist mount while the scanner is still reading tags.
slow_catalog_leaves_the_bridge_running() ->
    with_playlists(fun(_Port, _Dir) ->
        Pid = whereis(playout_instances),
        ?assert(is_pid(Pid)),
        ok = sys:suspend(playout_scanner),
        try
            Pid ! catalog,
            timer:sleep(7000),
            ?assertEqual(Pid, whereis(playout_instances))
        after
            sys:resume(playout_scanner)
        end,
        ?assertEqual([], playout_instances:which_children())
    end).

the_decoder(Name) ->
    case the_queue(Name) of
        undefined -> undefined;
        Q -> gen_server:call(Q, decoder)
    end.

the_queue(Name) ->
    %% the state record's third field is instances: name => supervisor pid
    Inst = element(3, sys:get_state(playout_instances)),
    case maps:find(Name, Inst) of
        {ok, Sup} -> playout_instance:sibling(Sup, playout_queue);
        error -> undefined
    end.

now_ref(Name) ->
    R = make_ref(),
    whereis(playout_instances) ! {now, self(), Name, R},
    receive
        {now, R, none} -> none;
        {now, R, #{ref := Ref}} -> Ref
    after 1000 -> timeout
    end.

await_ref(Name) ->
    case now_ref(Name) of
        Ref when is_list(Ref) -> Ref;
        _ -> timer:sleep(200), await_ref(Name)
    end.
