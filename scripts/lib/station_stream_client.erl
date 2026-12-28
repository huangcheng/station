%%% Test-only external client: a SOURCE pushing bytes and a LISTENER on the
%%% same mount, both staying connected across an upgrade. The listener's
%%% byte count is written to CountFile every 200 ms so a shell test can read
%%% it without talking to this process.
-module(station_stream_client).
-export([start/3]).

-define(RECV_TIMEOUT, 100).
-define(REPORT_EVERY, 200).

-spec start(inet:port_number(), string(), file:filename()) -> no_return().
start(Port, Mount, CountFile) ->
    process_flag(trap_exit, true),
    %% The listener only connects once the source is accepted, as a real
    %% client would; otherwise it races the mount into a 404.
    Self = self(),
    Source = spawn_link(fun() -> source(Port, Mount, Self) end),
    receive
        mounted -> ok;
        %% Surface the real handshake error now, not a generic timeout later.
        {'EXIT', Source, Why} -> io:format("source exited: ~p~n", [Why]), halt(1)
    after 6000 -> io:format("source never accepted~n"), halt(1)
    end,
    Listener = spawn_link(fun() -> listener(Port, Mount, CountFile) end),
    %% A second listener that asks for ICY metadata: an upgrade must not
    %% break the framing, which is a different code path than the audio.
    MetaListener = spawn_link(fun() -> meta_listener(Port, Mount, CountFile ++ ".meta") end),
    receive
        {'EXIT', Source, SourceReason} -> io:format("source exited: ~p~n", [SourceReason]), halt(1);
        {'EXIT', Listener, ListenerReason} -> io:format("listener exited: ~p~n", [ListenerReason]), halt(1);
        {'EXIT', MetaListener, MetaReason} -> io:format("meta listener exited: ~p~n", [MetaReason]), halt(1)
    end.

source(Port, Mount, Parent) ->
    {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {packet, raw}, {active, false}]),
    B64 = base64:encode_to_string("source:hackme"),
    ok = gen_tcp:send(S, ["SOURCE ", Mount, " ICE/1.0\r\n",
                          "Authorization: Basic ", B64, "\r\n",
                          "ice-name: upgrade-test\r\n",
                          "ice-title: baseline title\r\n",
                          "content-type: audio/mpeg\r\n\r\n"]),
    {ok, <<"HTTP/1.0 200 OK", _/binary>>} = gen_tcp:recv(S, 0, 5000),
    Parent ! mounted,
    push(S).

push(S) ->
    ok = gen_tcp:send(S, binary:copy(<<16#FF, 16#FB, 16#90, 16#00>>, 4096)),
    receive after 20 -> ok end,
    push(S).

listener(Port, Mount, CountFile) ->
    {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {packet, raw}, {active, false}]),
    ok = gen_tcp:send(S, ["GET ", Mount, " HTTP/1.1\r\nHost: x\r\n\r\n"]),
    {ok, First} = gen_tcp:recv(S, 0, 5000),
    %% The head may arrive split across reads, so accumulate until the blank
    %% line is seen, and only then check the status line. The mount burst
    %% follows the head back to back, so audio already read with the head
    %% must be counted.
    {Head, Body} = head_end(S, First),
    <<"HTTP/1.0 200 OK", _/binary>> = Head,
    listen(S, byte_size(Body), now_ms() + ?REPORT_EVERY, CountFile).

%% Returns the complete response head and the bytes that followed its end.
%% A server that closes or stalls mid-head is reported as such, not as a
%% bare badmatch on the recv result.
head_end(S, Buf) ->
    case binary:split(Buf, <<"\r\n\r\n">>) of
        [_] ->
            case gen_tcp:recv(S, 0, 5000) of
                {ok, More} -> head_end(S, <<Buf/binary, More/binary>>);
                {error, timeout} -> io:format("timed out waiting for the end of the response head~n"), halt(1);
                {error, closed} -> io:format("server closed while sending the response head~n"), halt(1)
            end;
        [Head, Body] -> {Head, Body}
    end.

now_ms() -> erlang:monotonic_time(millisecond).

%% Drain as fast as the socket delivers; a listener that falls behind by more
%% than queue-size is evicted as slow, which would fail the test for the
%% wrong reason. The count is published on a clock, so a steady stream of
%% data (a socket that is never idle) still reports.
listen(S, Total, Due, CountFile) ->
    case gen_tcp:recv(S, 0, ?RECV_TIMEOUT) of
        {ok, Data} ->
            Total1 = Total + byte_size(Data),
            case now_ms() >= Due of
                true ->
                    report(CountFile, Total1),
                    listen(S, Total1, now_ms() + ?REPORT_EVERY, CountFile);
                false ->
                    listen(S, Total1, Due, CountFile)
            end;
        {error, timeout} ->
            %% Idle: still publish, but on the same clock as the data path,
            %% so a quiet socket does not rewrite the count every recv.
            case now_ms() >= Due of
                true -> report(CountFile, Total), listen(S, Total, now_ms() + ?REPORT_EVERY, CountFile);
                false -> listen(S, Total, Due, CountFile)
            end;
        {error, closed} ->
            io:format("listener closed by server~n"),
            halt(1)
    end.

%% A listener with icy-metadata: 1. It counts the metadata frames it has
%% seen, so the shell can assert the framing survives a code upgrade.
meta_listener(Port, Mount, File) ->
    {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {packet, raw}, {active, false}]),
    ok = gen_tcp:send(S, ["GET ", Mount, " HTTP/1.1\r\nHost: x\r\nicy-metadata: 1\r\n\r\n"]),
    {ok, First} = gen_tcp:recv(S, 0, 5000),
    {Head, Body} = head_end(S, First),
    <<"HTTP/1.0 200 OK", _/binary>> = Head,
    Interval = case re:run(Head, <<"icy-metaint:\\s*([0-9]+)">>, [{capture, [1], binary}]) of
                   {match, [N]} -> binary_to_integer(N);
                   _ -> io:format("no icy-metaint in the response head: ~s~n", [Head]), halt(1)
               end,
    meta_loop(S, Body, Interval, 0, now_ms() + ?REPORT_EVERY, File).

meta_loop(S, Buf, Interval, Frames, Due, File) ->
    case now_ms() >= Due of
        true -> report(File, Frames), meta_loop(S, Buf, Interval, Frames, now_ms() + ?REPORT_EVERY, File);
        false -> ok
    end,
    case gen_tcp:recv(S, 0, ?RECV_TIMEOUT) of
        {ok, Data} ->
            {Rest, Seen} = meta_frames(<<Buf/binary, Data/binary>>, Interval),
            meta_loop(S, Rest, Interval, Frames + Seen, Due, File);
        {error, timeout} -> meta_loop(S, Buf, Interval, Frames, Due, File);
        {error, closed} -> io:format("meta listener closed by server~n"), halt(1)
    end.

%% The ICY framing: Interval audio bytes, a length byte whose value times
%% sixteen is the metadata block, then the next frame. A frame whose block
%% names StreamTitle is a metadata update. Anything left over is kept for
%% the next read.
meta_frames(Buf, Interval) -> meta_frames(Buf, Interval, 0).

meta_frames(Buf, Interval, Seen) when byte_size(Buf) >= Interval + 1 ->
    case Buf of
        <<_:Interval/binary, 0, Rest/binary>> -> meta_frames(Rest, Interval, Seen);
        <<_:Interval/binary, Len, Block/binary>> when Len > 0 ->
            Bytes = Len * 16,
            case byte_size(Block) >= Bytes of
                true ->
                    <<Meta:Bytes/binary, Rest/binary>> = Block,
                    More = case binary:match(Meta, <<"StreamTitle">>) of
                               nomatch -> 0;
                               _ -> 1
                           end,
                    meta_frames(Rest, Interval, Seen + More);
                false -> {Buf, Seen}
            end;
        _ -> {Buf, Seen}
    end;
meta_frames(Buf, _Interval, Seen) -> {Buf, Seen}.

%% Write-then-rename so a reader never sees a truncated or empty file.
report(CountFile, Total) ->
    Tmp = CountFile ++ ".tmp",
    ok = file:write_file(Tmp, integer_to_list(Total) ++ "\n"),
    ok = file:rename(Tmp, CountFile).
