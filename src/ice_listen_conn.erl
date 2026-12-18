%%%-------------------------------------------------------------------
%% @doc One listener connection: sends the ICY response head, the burst,
%% then frames live audio with in-band metadata. Keeps a byte count of
%% data the socket has not accepted and closes itself as a slow listener
%% past queue-size. Understands {kick, Mount} and {move, DestMount}.
%% @end
%%%-------------------------------------------------------------------
-module(ice_listen_conn).

-export([handle/5]).

-define(MAX_META_BYTES, (255 * 16)).

inet_setopts(Socket, Opts) ->
    case ice_http:transport(Socket) of
        ssl -> ssl:setopts(Socket, Opts);
        gen_tcp -> inet:setopts(Socket, Opts)
    end.

-record(client, {
    socket :: ice_http:socket(),
    mount :: binary(),
    id :: pos_integer(),
    metaint :: pos_integer() | undefined,
    offset = 0 :: non_neg_integer(),
    pending_title = <<>> :: binary(),
    queue_size :: pos_integer(),
    started :: erlang:monotonic_time()
}).

%% Serve a GET/HEAD on a live mount. Mount is resolved (aliases applied)
%% by the caller. Returns when the listener disconnects or is evicted.
-spec handle(ice_http:socket(), binary(), binary(), [{binary(), binary()}], binary()) -> ok.
handle(Socket, Method, Mount, Headers, Peer) ->
    Agent = case ice_http:header(Headers, <<"user-agent">>) of
        undefined -> <<"Unknown">>;
        A -> A
    end,
    case ice_mount:subscribe(Mount, self()) of
        {ok, Id, Burst, Props} ->
            %% Authenticate before sending anything. A rejection undoes the
            %% subscribe so the listener count stays honest.
            case ice_auth:listener(Mount, Headers, Id, Peer, Agent) of
                {error, rejected} ->
                    ice_mount:unsubscribe(Mount, self()),
                    ice_http:respond(Socket, <<"401 Unauthorized">>,
                                     [{<<"WWW-Authenticate">>, <<"Basic realm=\"Icecast2\"">>}], <<>>);
                {ok, #{timelimit := Timelimit}} ->
                    start_stream(Socket, Method, Mount, Headers, Peer, Agent, Timelimit,
                                 Id, Burst, Props)
            end;
        {error, full} ->
            ice_http:respond(Socket, <<"503 Service Unavailable">>, [], <<"Server is full\n">>);
        {error, no_mount} ->
            ice_http:respond(Socket, <<"404 Not Found">>, [{<<"Content-Type">>, <<"text/plain">>}],
                             <<"No such mountpoint.\n">>)
    end.

%% Headers are sent, then the burst, then the live loop. A HEAD stops here.
start_stream(Socket, Method, Mount, Headers, Peer, Agent, Timelimit, Id, Burst, Props) ->
    Head = response_head(Mount, Headers, Props),
    case ice_http:send(Socket, Head) of
        ok when Method =:= <<"GET">> ->
            #{queue_size := Queue} = ice_config:get(limits),
            State = #client{socket = Socket, mount = Mount, id = Id,
                            metaint = metaint(Headers, Mount), queue_size = Queue},
            case Timelimit of
                undefined -> ok;
                Secs -> erlang:send_after(timer:seconds(Secs), self(), kick)
            end,
            put(ice_listener_meta, {Headers, Peer, Agent, erlang:monotonic_time()}),
            %% A passive socket never reports a disconnect; active,once lets
            %% tcp_closed arrive so unsubscribe and auth logout fire.
            _ = inet_setopts(Socket, [{active, once}]),
            case send_framed(Burst, State) of
                {ok, State1} -> loop(Socket, Mount, Id, State1);
                stop -> finish(Mount, State)
            end;
        ok ->
            ice_mount:unsubscribe(Mount, self()),
            ok;
        Err ->
            ice_mount:unsubscribe(Mount, self()),
            Err
    end.

response_head(Mount, Headers, Props) ->
    WantMeta = ice_http:header(Headers, <<"icy-metadata">>) =:= <<"1">>,
    Type = maps:get(<<"content-type">>, Props, <<"application/ogg">>),
    Name = maps:get(<<"ice-name">>, Props, <<>>),
    Genre = maps:get(<<"ice-genre">>, Props, <<>>),
    Url = maps:get(<<"ice-url">>, Props, <<>>),
    Br = maps:get(<<"ice-bitrate">>, Props, <<>>),
    Description = maps:get(<<"ice-description">>, Props, <<>>),
    Base = [{<<"Content-Type">>, Type},
            {<<"icy-name">>, Name}, {<<"icy-genre">>, Genre}, {<<"icy-url">>, Url},
            {<<"icy-pub">>, maps:get(<<"ice-public">>, Props, <<"-1">>)},
            {<<"Cache-Control">>, <<"no-cache">>}],
    WithBr = case Br of <<>> -> Base; _ -> [{<<"icy-br">>, Br} | Base] end,
    WithDesc = case Description of <<>> -> WithBr; _ -> [{<<"icy-description">>, Description} | WithBr] end,
    WithMeta = case WantMeta of
        true -> [{<<"icy-metaint">>, integer_to_binary(metaint(Headers, Mount))} | WithDesc];
        false -> WithDesc
    end,
    %% Streams have no length; emit the head ourselves rather than via
    %% ice_http:respond, which adds Content-Length.
    [<<"HTTP/1.0 200 OK\r\n">>,
     [[K, <<": ">>, V, <<"\r\n">>] || {K, V} <- WithMeta, V =/= <<>>],
     <<"\r\n">>].

metaint(Headers, Mount) ->
    case ice_http:header(Headers, <<"icy-metadata">>) of
        <<"1">> ->
            %% Mount setting, else a root-level default, else Icecast's 16000.
            case ice_config:mount(Mount) of
                {ok, #{mp3_metadata_interval := N}} -> to_int(N);
                _ -> to_int(ice_config:get(mp3_metadata_interval, 16000))
            end;
        _ ->
            undefined
    end.

loop(Socket, Mount, Id, State) ->
    receive
        {audio, Bytes} ->
            case send_framed(Bytes, State) of
                {ok, State1} -> loop(Socket, Mount, Id, State1);
                stop -> finish(Mount, State)
            end;
        {title, Title} ->
            loop(Socket, Mount, Id, State#client{pending_title = Title});
        {kick, _} ->
            finish(Mount, State);
        kick ->
            %% max-listener-duration or the URL auth timelimit elapsed.
            finish(Mount, State);
        {move, Dest} ->
            %% /admin/moveclients: leave this mount and join Dest, which the
            %% admin has verified is live. The new burst goes out framed.
            ok = ice_mount:unsubscribe(Mount, self()),
            case ice_mount:subscribe(Dest, self()) of
                {ok, NewId, Burst, _Props} ->
                    erlang:put(ice_backlog, 0),
                    case send_framed(Burst, State#client{mount = Dest, id = NewId, offset = 0,
                                                         metaint = metaint([], Dest)}) of
                        {ok, State1} -> loop(Socket, Dest, NewId, State1);
                        stop -> finish(Dest, State)
                    end;
                _ ->
                    finish(Mount, State)
            end;
        {mount_down, _} ->
            finish(Mount, State);
        {tcp_closed, Socket} -> finish(Mount, State);
        {tcp_error, Socket, _} -> finish(Mount, State);
        {ssl_closed, Socket} -> finish(Mount, State);
        {tcp, Socket, _} ->
            _ = inet_setopts(Socket, [{active, once}]),
            loop(Socket, Mount, Id, State);
        {ssl, Socket, _} ->
            _ = inet_setopts(Socket, [{active, once}]),
            loop(Socket, Mount, Id, State);
        _ ->
            loop(Socket, Mount, Id, State)
    end.

finish(Mount, _State) ->
    ice_mount:unsubscribe(Mount, self()),
    case get(ice_listener_meta) of
        {Headers, Peer, Agent, Since} ->
            Secs = (erlang:monotonic_time() - Since) div 1000000000,
            ice_auth:listener_remove(Mount, Headers, 0, Peer, Agent, Secs);
        undefined ->
            ok
    end,
    ok.

%% Frame Bytes at the client's metaint and write them. Returns stop when
%% the unsent backlog exceeds queue-size.
send_framed(Bytes, #client{metaint = undefined} = State) ->
    write(Bytes, State);
send_framed(Bytes, #client{metaint = Interval, offset = Offset, pending_title = Title} = State) ->
    {Framed, Offset1, Pending} = frame(Bytes, Offset, Interval, Title),
    case write(Framed, State#client{offset = Offset1, pending_title = Pending}) of
        {ok, S1} -> {ok, S1#client{pending_title = Pending}};
        stop -> stop
    end.

%% Backlog is the audio still queued in this process's mailbox while the
%% socket is busy. A listener that never reads eventually blocks the
%% driver; from then on every cast from the mount piles up here. Once
%% that pile exceeds queue-size the listener is a slow one and is dropped.
write(Data, #client{socket = Socket, queue_size = Queue} = State) ->
    case queued_audio_bytes() + iolist_size(Data) > Queue of
        true ->
            ok = ice_stats:bump({slow_listeners, State#client.mount}),
            stop;
        false ->
            case ice_http:send(Socket, Data) of
                ok ->
                    ok = ice_stats:bump({bytes_sent, State#client.mount}, iolist_size(Data)),
                    {ok, State};
                {error, _} -> stop
            end
    end.

%% Bytes of {audio, _} messages waiting in the mailbox right now.
queued_audio_bytes() ->
    {messages, Msgs} = process_info(self(), messages),
    lists:foldl(fun({audio, B}, N) -> N + byte_size(B); (_, N) -> N end, 0, Msgs).

%% ICY framing: every Interval audio bytes, one length byte then that many
%% 16-byte blocks of metadata (zero length = no metadata).
frame(Audio, Offset, Interval, Title) ->
    frame_loop(Audio, Offset, Interval, Title, []).

frame_loop(<<>>, Offset, _Interval, Title, Acc) ->
    {iolist_to_binary(lists:reverse(Acc)), Offset, Title};
frame_loop(Audio, Offset, Interval, Title, Acc) ->
    Remain = Interval - Offset,
    Size = byte_size(Audio),
    case Size < Remain of
        true ->
            frame_loop(<<>>, Offset + Size, Interval, Title, [Audio | Acc]);
        false ->
            <<Chunk:Remain/binary, Rest/binary>> = Audio,
            Meta = meta_block(Title),
            frame_loop(Rest, 0, Interval, <<>>, [Meta, Chunk | Acc])
    end.

meta_block(<<>>) ->
    <<0>>;
meta_block(Title) ->
    Bin = <<"StreamTitle='", (clean(Title))/binary, "';">>,
    Blocks = (byte_size(Bin) + 15) div 16,
    PadLen = Blocks * 16 - byte_size(Bin),
    <<Blocks:8, Bin/binary, 0:PadLen/unit:8>>.

clean(Title) ->
    << <<(case C of $' -> $\s; _ -> <<C>> end)/binary>> || <<C>> <= Title >>.

to_int(N) when is_integer(N) -> N;
to_int(S) -> case string:to_integer(S) of {I, _} -> I; _ -> 16000 end.
