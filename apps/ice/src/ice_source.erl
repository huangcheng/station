%%%-------------------------------------------------------------------
%% @doc Source-side protocol: SOURCE / PUT / Shoutcast handshake, then a
%% loop that reads body bytes into the mount until the socket closes or
%% source-timeout elapses with no data. The source process is the mount's
%% owner: when it exits the mount goes away.
%% @end
%%%-------------------------------------------------------------------
-module(ice_source).

-export([handle/4, check_auth/2, shoutcast/4, admin_cgi/5]).

%% Handle a SOURCE or PUT request on Socket. Returns when the source ends.
-spec handle(ice_http:socket(), binary(), [{binary(), binary()}], binary()) -> ok.
handle(Socket, Path, Headers, Peer) ->
    {M, _Q} = split_path(Path),
    case check_auth(M, Headers) of
        ok -> handshake_ok(Socket, M, Headers, Peer);
        {error, Status} -> ice_http:respond(Socket, Status, [auth_challenge()])
    end.

%% Authorization for a source on Mount: the mount's own username/password
%% when configured, else the global source-password. Admin requests (metadata
%% updates) are also allowed with the admin credentials.
-spec check_auth(binary(), [{binary(), binary()}]) -> ok | {error, binary()}.
check_auth(Mount, Headers) ->
    case ice_http:basic_auth(Headers) of
        undefined ->
            {error, <<"401 Unauthorized">>};
        {User, Pass} ->
            Auth = ice_config:get(auth),
            %% A mount with its own password accepts only that; otherwise
            %% the global source-password applies. Admin creds always work.
            MountOwn = case ice_config:mount(Mount) of
                {ok, M} when is_map_key(password, M) -> {user(M, <<"source">>), pass(M)};
                _ -> undefined
            end,
            Global = {<<"source">>, unicode:characters_to_binary(maps:get(source_password, Auth, ""))},
            AdminCreds = {unicode:characters_to_binary(maps:get(admin_user, Auth, "admin")),
                          unicode:characters_to_binary(maps:get(admin_password, Auth, ""))},
            Accepted = case MountOwn of
                undefined -> [Global, AdminCreds];
                _ -> [MountOwn, AdminCreds]
            end,
            case lists:member({User, Pass}, Accepted) of
                true -> ok;
                false -> {error, <<"401 Unauthorized">>}
            end
    end.

user(M, Default) ->
    case maps:get(username, M, undefined) of
        undefined -> Default;
        U -> unicode:characters_to_binary(U)
    end.

pass(M) ->
    unicode:characters_to_binary(maps:get(password, M, "")).

handshake_ok(Socket, Mount, Headers, Peer) ->
    Props = source_props(Headers, Peer),
    {User, Pass} = case ice_http:basic_auth(Headers) of
        undefined -> {<<>>, <<>>};
        UP -> UP
    end,
    case ice_auth:source(Mount, User, Pass, Peer) of
        ok -> attach_source(Socket, Mount, Props);
        {error, Reason} ->
            ice_log:warning("source: stream_auth rejected ~ts: ~p", [Mount, Reason]),
            ice_http:respond(Socket, <<"401 Unauthorized">>, [auth_challenge()])
    end.

attach_source(Socket, Mount, Props) ->
    Peer = maps:get(<<"source_ip">>, Props, <<>>),
    case ice_mount:attach(Mount, self(), Props) of
        {ok, _} ->
            ok = ice_http:send(Socket, <<"HTTP/1.0 200 OK\r\n\r\n">>),
            ice_log:info("source: ~ts connected from ~s", [Mount, Peer]),
            pump(Socket, Mount);
        {error, mount_in_use} ->
            ice_log:warning("source: ~ts already in use", [Mount]),
            ice_http:respond(Socket, <<"403 Forbidden">>, [], <<"Mountpoint in use\n">>);
        {error, source_limit} ->
            ice_http:respond(Socket, <<"403 Forbidden">>, [], <<"too many sources connected\n">>)
    end.

%% Every ice-* header is kept verbatim as a source stat, plus the
%% content-type and user-agent the source sent.
source_props(Headers, Peer) ->
    Drop = [<<"ice-public">>],
    Props0 = maps:from_list([{ Name, V} || {Name, V} <- Headers,
                              binary:longest_common_prefix([Name, <<"ice-">>]) =:= 4,
                              not lists:member(Name, Drop)] ++
                             [{<<"content-type">>, V} || {<<"content-type">>, V} <- Headers] ++
                             [{<<"user_agent">>, V} || {<<"user-agent">>, V} <- Headers] ++
                             [{<<"source_ip">>, Peer}]),
    Props0#{<<"ice-public">> => case proplists:get_value(<<"ice-public">>, Headers, undefined) of
                                    undefined -> <<"-1">>;
                                    V -> V
                                end}.

%% Read audio until the peer closes or source-timeout passes with no data.
pump(Socket, Mount) ->
    #{source_timeout := Timeout} = ice_config:get(limits),
    case ice_http:recv(Socket, 0, timer:seconds(Timeout)) of
        {ok, Data} when byte_size(Data) > 0 ->
            _ = ice_mount:push(Mount, Data),
            pump(Socket, Mount);
        {ok, _} ->
            pump(Socket, Mount);
        {error, closed} ->
            ok;
        {error, timeout} ->
            ice_log:info("source: ~ts timed out", [Mount]),
            ice_http:close(Socket);
        {error, Reason} ->
            ice_log:info("source: ~ts error ~p", [Mount, Reason]),
            ok
    end.

%% Shoutcast v1 source. FirstLine is the password line already read by
%% the client peek. Answer ICY 200 OK, read icy-* headers to a blank
%% line, then audio on the same socket.
-spec shoutcast(ice_http:socket(), binary(), binary(), binary()) -> ok.
shoutcast(Socket, Mount, FirstLine, Peer) ->
    Pass = string:trim(FirstLine),
    Expected = unicode:characters_to_binary(maps:get(source_password, ice_config:get(auth), "")),
    case Pass =:= Expected of
        true ->
            ok = ice_http:send(Socket, <<"ICY 200 OK\r\n">>),
            shoutcast_headers(Socket, Mount, Peer, #{<<"source_ip">> => Peer,
                                                      <<"user_agent">> => <<"Shoutcast DSP">>});
        false ->
            ice_log:warning("shoutcast: bad password for ~ts", [Mount]),
            ice_http:send(Socket, <<"ICY 401 Unauthorized\r\n">>)
    end.

shoutcast_headers(Socket, Mount, _Peer, Props) ->
    shoutcast_lines(Socket, Mount, Props, <<>>).

%% Read headers line by line from a raw socket: buffer until a blank line.
shoutcast_lines(Socket, Mount, Props, Buf) ->
    case binary:split(Buf, <<"\r\n">>) of
        [Line, Rest] ->
            case Line of
                <<>> -> shoutcast_attach(Socket, Mount, Props);
                _ ->
                    Props1 = case binary:split(Line, <<":">>) of
                        [K, V] ->
                            Lower = string:lowercase(string:trim(K)),
                            %% Shoutcast DSP sends icy-* already prefixed; other
                            %% headers (e.g. "bitrate") get the prefix.
                            Key = case Lower of
                                <<"content-type">> -> <<"content-type">>;
                                <<"icy-", _/binary>> -> Lower;
                                Other -> <<"icy-", Other/binary>>
                            end,
                            Props#{Key => string:trim(V)};
                        _ ->
                            Props
                    end,
                    shoutcast_lines(Socket, Mount, Props1, Rest)
            end;
        _ ->
            case ice_http:recv(Socket, 0, timer:seconds(10)) of
                {ok, Data} -> shoutcast_lines(Socket, Mount, Props, <<Buf/binary, Data/binary>>);
                {error, _} -> ok
            end
    end.

shoutcast_attach(Socket, Mount, Props) ->
    case ice_mount:attach(Mount, self(), Props) of
        {ok, _} -> pump(Socket, Mount);
        {error, mount_in_use} -> ice_http:send(Socket, <<"ICY 403 Forbidden\r\n">>);
        {error, source_limit} -> ice_http:send(Socket, <<"ICY 403 Forbidden\r\n">>)
    end.

%% Shoutcast metadata update: POST /admin.cgi?pass=X&mode=updinfo&song=Y
-spec admin_cgi(ice_http:socket(), binary(), [{binary(), binary()}], binary(), binary()) -> ok.
admin_cgi(Socket, Path, _Headers, _Peer, Mount) ->
    Q = case binary:split(Path, <<"?">>) of
        [_, Qs] -> ice_http:parse_query(Qs);
        [_] -> []
    end,
    Pass = proplists:get_value(<<"pass">>, Q, <<>>),
    Expected = unicode:characters_to_binary(maps:get(source_password, ice_config:get(auth), "")),
    case Pass =:= Expected of
        true ->
            Song = proplists:get_value(<<"song">>, Q, <<>>),
            %% As admin.c, for a mount with no source: 400, "Source does not
            %% exist". Answering 200 here dropped an update that raced the
            %% source's own attach, and the client never knew.
            case ice_mount:set_title(Mount, Song) of
                ok -> ice_http:respond(Socket, <<"200 OK">>, [], <<"OK">>);
                {error, no_mount} -> ice_http:respond(Socket, <<"400 Bad Request">>, [], <<"Source does not exist\n">>)
            end;
        false ->
            ice_http:respond(Socket, <<"401 Unauthorized">>, [], <<>>)
    end.

split_path(Path) ->
    case binary:split(Path, <<"?">>) of
        [P, Q] -> {P, Q};
        [P] -> {P, <<>>}
    end.

auth_challenge() ->
    {<<"WWW-Authenticate">>, <<"Basic realm=\"Icecast2\"">>}.
