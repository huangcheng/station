%%% Test-only external client: a SOURCE pushing bytes and a LISTENER on the
%%% same mount, both staying connected across an upgrade. The listener's
%%% byte count is appended to CountFile every 200 ms so a shell test can
%%% read it without talking to this process.
-module(station_stream_client).
-export([start/3]).

-spec start(inet:port_number(), string(), file:filename()) -> no_return().
start(Port, Mount, CountFile) ->
    process_flag(trap_exit, true),
    %% The listener only connects once the source is accepted, as a real
    %% client would; otherwise it races the mount into a 404.
    Self = self(),
    Source = spawn_link(fun() -> source(Port, Mount, Self) end),
    receive mounted -> ok
    after 6000 -> io:format("source never accepted~n"), halt(1)
    end,
    Listener = spawn_link(fun() -> listener(Port, Mount, CountFile) end),
    receive
        {'EXIT', Source, Reason} -> io:format("source exited: ~p~n", [Reason]), halt(1);
        {'EXIT', Listener, Reason} -> io:format("listener exited: ~p~n", [Reason]), halt(1)
    end.

source(Port, Mount, Parent) ->
    {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {packet, raw}, {active, false}]),
    B64 = base64:encode_to_string("source:hackme"),
    ok = gen_tcp:send(S, ["SOURCE ", Mount, " ICE/1.0\r\n",
                          "Authorization: Basic ", B64, "\r\n",
                          "ice-name: upgrade-test\r\n",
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
    {ok, <<"HTTP/1.0 200 OK", _/binary>>} = gen_tcp:recv(S, 0, 5000),
    report(CountFile, 0),
    listen(S, 0, CountFile).

listen(S, Total, CountFile) ->
    receive
    after 200 -> report(CountFile, Total)
    end,
    case gen_tcp:recv(S, 0, 0) of
        {ok, Data} -> listen(S, Total + byte_size(Data), CountFile);
        {error, closed} -> io:format("listener closed by server~n"), halt(1);
        {error, timeout} -> listen(S, Total, CountFile)
    end.

report(CountFile, Total) ->
    ok = file:write_file(CountFile, integer_to_list(Total) ++ "\n").
