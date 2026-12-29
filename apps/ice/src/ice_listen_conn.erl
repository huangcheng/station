%%%-------------------------------------------------------------------
%% @doc One listener connection: sends the ICY response head, the burst,
%% then frames live audio with in-band metadata. Keeps a byte count of
%% data the socket has not accepted and closes itself as a slow listener
%% past queue-size. Understands {kick, Mount} and {move, DestMount}.
%% @end
%%%-------------------------------------------------------------------
-module(ice_listen_conn).

-export([handle/5, move_to_new/5]).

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
    headers = [] :: [{binary(), binary()}],
    mount_pid :: pid() | undefined,
    mount_ref = undefined :: reference() | undefined,
    peer = <<>> :: binary(),
    agent = <<>> :: binary(),
    queue_size :: pos_integer(),
    started :: erlang:monotonic_time()
}).

%% Serve a GET/HEAD on a live mount. Mount is resolved (aliases applied)
%% by the caller. Returns when the listener disconnects or is evicted.
-spec handle(ice_http:socket(), binary(), binary(), [{binary(), binary()}], binary()) -> ok.
handle(Socket, Method, Mount, Headers, Peer) ->
    case ice_hooks:admit_listener() of
        true -> listen(Socket, Method, Mount, Headers, Peer);
        false -> full(Socket)
    end.

full(Socket) ->
    ice_http:respond(Socket, <<"503 Service Unavailable">>, [], <<"Server is full\n">>).

listen(Socket, Method, Mount, Headers, Peer) ->
    Agent = case ice_http:header(Headers, <<"user-agent">>) of
        undefined -> <<"Unknown">>;
        A -> A
    end,
    case ice_mount:subscribe(Mount, self(), Peer, Agent, atom_to_binary(node(), utf8)) of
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
            %% fallback-when-full: a full mount sends new listeners on.
            case ice_fallback:when_full(Mount) andalso ice_fallback:resolve(Mount) of
                {mount, Dest} ->
                    ice_stats:bump(listener_connections),
                    move_to(Socket, Mount, Dest, #client{socket = Socket, headers = Headers,
                                                         peer = Peer, agent = Agent}, Headers, true);
                _ ->
                    ice_http:respond(Socket, <<"503 Service Unavailable">>, [], <<"Server is full\n">>)
            end;
        {error, no_mount} ->
            %% No source here: the docs send the listener down the fallback chain.
            case ice_fallback:resolve(Mount) of
                {mount, Dest} -> move_to(Socket, Mount, Dest, #client{socket = Socket}, Headers);
                {file, Path} ->
                    case ice_file_source:ensure(Mount, Path) of
                        {ok, _} -> listen(Socket, Method, Mount, Headers, Peer);
                        _ -> not_found(Socket)
                    end;
                none -> not_found(Socket)
            end
    end.

not_found(Socket) ->
    ice_http:respond(Socket, <<"404 Not Found">>, [{<<"Content-Type">>, <<"text/plain">>}],
                     <<"No such mountpoint.\n">>).

%% A listener that arrived while the mount had no source and was routed
%% here by the fallback chain: send Dest's head and stream from it.
-spec move_to_new(ice_http:socket(), binary(), [{binary(), binary()}], binary(), binary()) -> ok.
move_to_new(Socket, Dest, Headers, Peer, Agent) ->
    case ice_hooks:admit_listener() of
        true -> move_to(Socket, Dest, Dest, #client{socket = Socket, peer = Peer, agent = Agent}, Headers, true);
        false -> full(Socket)
    end.

%% Wait up to Tries*100ms for Mount to be served by a process other
%% than Old. Old = undefined means any mount will do.
resume(Mount, _Old, 0) ->
    ice_mount:whereis_mount(Mount) =/= undefined;
resume(Mount, Old, Tries) ->
    case ice_mount:whereis_mount(Mount) of
        P when is_pid(P), P =/= Old -> true;
        _ -> receive after 100 -> resume(Mount, Old, Tries - 1) end
    end.

%% Continue on Dest. For a listener that was already streaming this is a
%% re-subscribe (headers already sent); a new connection (New = true) gets
%% Dest's response head first.
move_to(Socket, From, Dest, State, Headers) ->
    move_to(Socket, From, Dest, State, Headers, false).

move_to(Socket, _From, Dest, State, Headers, New) ->
    case ice_mount:subscribe(Dest, self(), State#client.peer, State#client.agent, atom_to_binary(node(), utf8)) of
        {ok, NewId, Burst, Props} ->
            New andalso ice_http:send(Socket, response_head(Dest, Headers, Props)),
            #{queue_size := Queue} = ice_config:get(limits),
            NewPid = ice_mount:whereis_mount(Dest),
            State1 = monitor_mount(#client{socket = Socket, mount = Dest, id = NewId,
                                           metaint = metaint(Headers, Dest), queue_size = Queue,
                                           headers = Headers, mount_pid = NewPid,
                                           peer = State#client.peer, agent = State#client.agent,
                                           pending_title = maps:get(<<"title">>, Props, <<>>)}, NewPid),
            _ = inet_setopts(Socket, [{active, once}]),
            case send_framed(Burst, State1) of
                {ok, State2} -> loop(Socket, Dest, NewId, State2);
                stop -> finish(Dest, State1)
            end;
        _ ->
            case New of
                true -> not_found(Socket);
                false -> finish(State#client.mount, State)
            end
    end.

%% Headers are sent, then the intro (if any), then the burst, then the
%% live loop. A HEAD stops here.
start_stream(Socket, Method, Mount, Headers, Peer, Agent, Timelimit, Id, Burst, Props) ->
    Head = response_head(Mount, Headers, Props),
    case ice_http:send(Socket, Head) of
        ok when Method =:= <<"GET">> ->
            #{queue_size := Queue} = ice_config:get(limits),
            MountPid = ice_mount:whereis_mount(Mount),
            State = (monitor_mount(#client{socket = Socket, mount = Mount, id = Id,
                                           metaint = metaint(Headers, Mount), queue_size = Queue,
                                           headers = Headers, mount_pid = MountPid,
                                           peer = Peer, agent = Agent,
                                           pending_title = maps:get(<<"title">>, Props, <<>>)}, MountPid)),
            %% URL-auth timelimit, then the mount's max-listener-duration:
            %% whichever comes first closes the listener.
            Timers = [T || T <- [Timelimit, max_duration(Mount)], T =/= undefined],
            [erlang:send_after(timer:seconds(Secs), self(), kick) || Secs <- Timers],
            put(ice_listener_meta, {Headers, Peer, Agent, erlang:monotonic_time()}),
            %% A passive socket never reports a disconnect; active,once lets
            %% tcp_closed arrive so unsubscribe and auth logout fire.
            _ = inet_setopts(Socket, [{active, once}]),
            %% An intro file plays before the normal stream: intro, then
            %% the burst (the stream's recent start), then live audio.
            Intro = case intro(Mount) of
                {ok, IntroBytes} -> IntroBytes;
                none -> <<>>
            end,
            case send_framed(Intro, State) of
                {ok, StateI} ->
                    case send_framed(Burst, StateI) of
                        {ok, State1} -> loop(Socket, Mount, Id, State1);
                        stop -> finish(Mount, StateI)
                    end;
                stop ->
                    finish(Mount, State)
            end;
        ok ->
            ice_mount:unsubscribe(Mount, self()),
            ok;
        Err ->
            ice_mount:unsubscribe(Mount, self()),
            Err
    end.

%% <max-listener-duration> in seconds.
max_duration(Mount) ->
    case ice_hooks:mount_settings(Mount, ice_config:mount(Mount)) of
        {ok, #{max_listener_duration := N}} -> to_int(N);
        _ -> undefined
    end.

%% <intro> names a file under webroot.
intro(Mount) ->
    case ice_hooks:mount_settings(Mount, ice_config:mount(Mount)) of
        {ok, #{intro := Name}} ->
            Web = maps:get(webroot, ice_config:get(paths), "./web"),
            Path = filename:join(Web, Name),
            case file:read_file(Path) of
                {ok, B} -> {ok, B};
                _ -> ice_log:warning("intro: cannot read ~ts", [Path]), none
            end;
        _ ->
            none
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
    MountHeaders = case ice_hooks:mount_settings(Mount, ice_config:mount(Mount)) of
        {ok, #{http_headers := Hs}} ->
            [[unicode:characters_to_binary(N), <<": ">>, unicode:characters_to_binary(V), <<"\r\n">>]
             || #{name := N, value := V} <- Hs];
        _ ->
            []
    end,
    [<<"HTTP/1.0 200 OK\r\n">>,
     [[K, <<": ">>, V, <<"\r\n">>] || {K, V} <- WithMeta, V =/= <<>>],
     MountHeaders,
     <<"\r\n">>].

metaint(Headers, Mount) ->
    case ice_http:header(Headers, <<"icy-metadata">>) of
        <<"1">> ->
            %% Mount setting, else a root-level default, else Icecast's 16000.
            case ice_hooks:mount_settings(Mount, ice_config:mount(Mount)) of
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
        {admission_down, _, process, _, _} ->
            finish(Mount, State);
        kick ->
            %% max-listener-duration or the URL auth timelimit elapsed.
            finish(Mount, State);
        {move, Dest} ->
            %% /admin/moveclients: leave this mount and join Dest, which the
            %% admin has verified is live. The new burst goes out framed.
            ok = ice_mount:unsubscribe(Mount, self()),
            case ice_mount:subscribe(Dest, self(), State#client.peer, State#client.agent,
                                     atom_to_binary(node(), utf8)) of
                {ok, NewId, Burst, NewProps} ->
                    erlang:put(ice_backlog, 0),
                    MovePid = ice_mount:whereis_mount(Dest),
                    State0 = monitor_mount(State#client{mount = Dest, id = NewId, offset = 0,
                                                        metaint = metaint([], Dest), mount_pid = MovePid,
                                                        pending_title = maps:get(<<"title">>, NewProps, <<>>)}, MovePid),
                    case send_framed(Burst, State0) of
                        {ok, State1} -> loop(Socket, Dest, NewId, State1);
                        stop -> finish(Dest, State0)
                    end;
                _ ->
                    finish(Mount, State)
            end;
        {mount_resume, Same} ->
            %% A real source took the mount over: wait for the old mount to go
            %% and the new one to appear, then re-attach.
            case resume(Same, State#client.mount_pid, 25) of
                true -> move_to(Socket, Same, Same, State, State#client.headers);
                false -> finish(Same, State)
            end;
        {mount_fallback, From, Dest} when From =:= Mount ->
            %% The source went away: follow the fallback chain. Dest was
            %% resolved on the mount's node; an extension may know a
            %% chain this node can still follow when there is none.
            ok = ice_mount:unsubscribe(From, self()),
            follow_or_finish(Socket, From, Dest, State);
        {mount_fallback, _StaleFrom, _} ->
            %% The DOWN for the old mount was handled first and the
            %% listener has already moved on; this one is late.
            loop(Socket, Mount, Id, State);
        {'DOWN', MRef, process, _Pid, _Reason} when MRef =:= State#client.mount_ref ->
            %% The mount is gone and its mount_fallback message may not
            %% arrive (it was killed, or its node was lost). Resolve what
            %% this node can still follow, then ask the hooks.
            ok = ice_mount:unsubscribe(Mount, self()),
            Dest = case ice_fallback:resolve(Mount) of
                      {mount, D} -> D;
                      _ -> none
                  end,
            follow_or_finish(Socket, Mount, Dest, State);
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

finish(Mount, State) ->
    case State#client.mount_ref of
        undefined -> ok;
        Ref -> erlang:demonitor(Ref, [flush])
    end,
    ice_mount:unsubscribe(Mount, self()),
    case get(ice_listener_meta) of
        {Headers, Peer, Agent, Since} ->
            Secs = (erlang:monotonic_time() - Since) div 1000000000,
            ice_auth:listener_remove(Mount, Headers, 0, Peer, Agent, Secs);
        undefined ->
            ok
    end,
    ok.

%% Dest is the fallback this node resolved for a mount that is gone;
%% the hooks may name another. Follow it, or finish the listener.
follow_or_finish(Socket, From, Dest, State) ->
    case ice_hooks:mount_lost(From, Dest) of
        {mount, D} -> move_to(Socket, From, D, State, State#client.headers);
        none -> finish(From, State)
    end.

%% Watch the mount pid: a DOWN for noproc or noconnection means the
%% mount is gone and no mount_fallback message will come.
monitor_mount(State, Pid) when is_pid(Pid) ->
    case State#client.mount_ref of
        undefined -> ok;
        Old -> erlang:demonitor(Old, [flush])
    end,
    State#client{mount_ref = erlang:monitor(process, Pid)};
monitor_mount(State, _) ->
    State.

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
            ok = ice_hooks:listener_bump(State#client.mount, State#client.mount_pid, slow_listeners, 1),
            stop;
        false ->
            case ice_http:send(Socket, Data) of
                ok ->
                    ok = ice_hooks:listener_bump(State#client.mount, State#client.mount_pid,
                                                 bytes_sent, iolist_size(Data)),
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
