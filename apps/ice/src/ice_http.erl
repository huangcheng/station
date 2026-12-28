%%%-------------------------------------------------------------------
%% @doc Minimal HTTP/1.0-1.1 request reading and response writing over a
%% TCP or SSL socket. Requests are bounded by a header limit and a timeout.
%% @end
%%%-------------------------------------------------------------------
-module(ice_http).

-export([read_request/2, read_request/3, respond/3, respond/4, peername/1, recv/3, send/2, close/1, peer/1,
         headers_to_map/1, header/2, basic_auth/1, parse_query/1, urldecode/1, transport/1]).
-export_type([socket/0, request/0]).

-type socket() :: inet:socket() | ssl:sslsocket().
-type headers() :: [{binary(), binary()}].
-type request() :: #{method => binary(), path => binary(), version => binary(),
                     headers => headers(), body => binary()}.

-define(HEADER_LIMIT, 65536).

%% Read one request head (and any body already received) from Socket.
-spec read_request(socket(), timeout()) -> {ok, request()} | {error, closed | timeout | too_large | bad_request}.
read_request(Socket, Timeout) ->
    read_request(Socket, Timeout, <<>>).

%% Prefix is data already read from the socket (e.g. a method peek).
read_request(Socket, Timeout, Prefix) ->
    Deadline = erlang:monotonic_time(millisecond) + Timeout,
    read_head(Socket, Prefix, Deadline).

read_head(Socket, Acc, Deadline) ->
    %% Check what we already have before waiting on the socket: a prefix
    %% from a method peek often holds the whole request.
    case head_end(Acc) of
        {ok, Head, Rest} ->
            parse_head(Head, Rest);
        too_large ->
            {error, too_large};
        nomatch ->
            Left = max(0, Deadline - erlang:monotonic_time(millisecond)),
            case recv(Socket, 0, Left) of
                {ok, Data} ->
                    read_head(Socket, <<Acc/binary, Data/binary>>, Deadline);
                {error, Reason} ->
                    {error, Reason}
            end
    end.

head_end(Buf) ->
    case binary:match(Buf, <<"\r\n\r\n">>) of
        {Pos, 4} when Pos + 4 =< ?HEADER_LIMIT ->
            {ok, binary:part(Buf, 0, Pos + 4), binary:part(Buf, Pos + 4, byte_size(Buf) - Pos - 4)};
        _ when byte_size(Buf) >= ?HEADER_LIMIT -> too_large;
        nomatch -> nomatch
    end.

parse_head(Head, Rest) ->
    [Line | Lines] = binary:split(Head, <<"\r\n">>, [global, trim_all]),
    case binary:split(Line, <<" ">>, [global]) of
        [Method, Path, Version] ->
            case parse_headers(Lines, []) of
                {ok, Headers} ->
                    {ok, #{method => Method, path => Path, version => Version, headers => Headers, body => Rest}};
                Err ->
                    Err
            end;
        _ ->
            {error, bad_request}
    end.

parse_headers([], Acc) -> {ok, lists:reverse(Acc)};
parse_headers([<<>> | _], Acc) -> {ok, lists:reverse(Acc)};
parse_headers([Line | Rest], Acc) ->
    case binary:split(Line, <<":">>) of
        [Name, Value] ->
            parse_headers(Rest, [{string:lowercase(string:trim(Name)), string:trim(Value)} | Acc]);
        _ ->
            {error, bad_request}
    end.

%% Send a status line and headers, then Body (omitted for HEAD).
-spec respond(socket(), binary(), headers(), iodata()) -> ok | {error, term()}.
respond(Socket, Status, Headers, Body) ->
    Head = [<<"HTTP/1.0 ">>, Status, <<"\r\n">>,
            [[K, <<": ">>, V, <<"\r\n">>] || {K, V} <- Headers],
            global_headers(Status),
            <<"Content-Length: ">>, integer_to_binary(iolist_size(Body)), <<"\r\n">>,
            <<"Connection: close\r\n\r\n">>],
    send(Socket, [Head, Body]).

respond(Socket, Status, Headers) ->
    respond(Socket, Status, Headers, <<>>).

%% <http-headers> from the config: sent on every response whose status
%% matches the header's status= (or all when absent). Only global headers
%% are sent on non-200 responses; mount headers apply to streams only.
global_headers(Status) ->
    Code = status_code(Status),
    Configured = try ice_config:get(http_headers) of L when is_list(L) -> L catch _:_ -> [] end,
    [header_line(N, V)
     || #{name := N, value := V, status := S} <- Configured,
        S =:= "*" orelse S =:= integer_to_list(Code)].

header_line(N, V) ->
    [unicode:characters_to_binary(N), <<": ">>, unicode:characters_to_binary(V), <<"\r\n">>].

status_code(Status) ->
    case binary:match(Status, <<" ">>) of
        {Pos, _} ->
            try binary_to_integer(binary:part(Status, 0, Pos)) catch _:_ -> 0 end;
        nomatch -> 0
    end.

-spec recv(socket(), non_neg_integer(), timeout()) -> {ok, binary()} | {error, term()}.
recv(Socket, Length, Timeout) ->
    %% The transport module goes in a variable: OTP 27 does not parse
    %% `transport(Socket):recv(...)` (a call as the module of a remote call).
    M = transport(Socket),
    M:recv(Socket, Length, Timeout).

-spec send(socket(), iodata()) -> ok | {error, term()}.
send(Socket, Data) ->
    M = transport(Socket),
    M:send(Socket, Data).

-spec close(socket()) -> ok.
close(Socket) ->
    M = transport(Socket),
    M:close(Socket).

%% Same socket module for TLS and plain TCP; decided per listener.
transport(S) when is_tuple(S), tuple_size(S) >= 1, element(1, S) =:= sslsocket -> ssl;
transport(_) -> gen_tcp.

-spec peer(socket()) -> {ok, binary()} | {error, term()}.
%% The peer's IP address tuple (for ACL checks), without the port.
peername(Socket) ->
    R = case transport(Socket) of
        ssl -> ssl:peername(Socket);
        gen_tcp -> inet:peername(Socket)
    end,
    case R of
        {ok, {Addr, _}} -> {ok, Addr};
        _ -> R
    end.

peer(Socket) ->
    %% TCP sockets use inet:peername; SSL sockets only ssl:peername.
    Result = case transport(Socket) of
        ssl -> ssl:peername(Socket);
        gen_tcp -> inet:peername(Socket)
    end,
    case Result of
        {ok, {Addr, _}} -> {ok, list_to_binary(inet:ntoa(Addr))};
        Err -> Err
    end.

-spec headers_to_map(headers()) -> #{binary() => binary()}.
headers_to_map(Headers) ->
    maps:from_list(Headers).

-spec header(#{binary() => binary()} | headers(), binary()) -> binary() | undefined.
header(Map, Name) when is_map(Map) -> maps:get(lower(Name), Map, undefined);
header(Headers, Name) when is_list(Headers) ->
    %% Parsed headers carry string keys; a binary name would never match
    %% them, so the name takes the keys' own form.
    Key = case Headers of
              [{K, _} | _] when is_binary(K) -> lower(Name);
              _ -> unicode:characters_to_list(lower(Name))
          end,
    case lists:keyfind(Key, 1, Headers) of
        {_, V} -> V;
        false -> undefined
    end.

lower(Name) -> string:lowercase(Name).

%% {User, Pass} from an Authorization: Basic header, or undefined.
-spec basic_auth(headers()) -> {binary(), binary()} | undefined.
basic_auth(Headers) ->
    case header(Headers, <<"authorization">>) of
        undefined -> undefined;
        Value ->
            case binary:split(Value, <<" ">>) of
                [<<"Basic">>, B64] ->
                    try base64:decode(B64) of
                        Decoded ->
                            case binary:split(Decoded, <<":">>) of
                                [U, P] -> {U, P};
                                _ -> undefined
                            end
                    catch _:_ -> undefined
                    end;
                _ -> undefined
            end
    end.

%% "?a=1&b=2" -> [{<<"a">>, <<"1">>}, {<<"b">>, <<"2">>}], percent-decoded.
-spec parse_query(binary()) -> [{binary(), binary()}].
parse_query(<<>>) -> [];
parse_query(Q) ->
    Q1 = case binary:first(Q) of $? -> binary:part(Q, 1, byte_size(Q) - 1); _ -> Q end,
    [case binary:split(Pair, <<"=">>) of
         [K, V] -> {urldecode(K), urldecode(V)};
         [K] -> {urldecode(K), <<>>}
     end || Pair <- binary:split(Q1, <<"&">>, [global]), Pair =/= <<>>].

-spec urldecode(binary()) -> binary().
urldecode(Bin) ->
    urldecode(Bin, <<>>).

urldecode(<<$%, H, L, Rest/binary>>, Acc) ->
    urldecode(Rest, <<Acc/binary, (hex(H) * 16 + hex(L))>>);
urldecode(<<$+, Rest/binary>>, Acc) ->
    urldecode(Rest, <<Acc/binary, $\s>>);
urldecode(<<C, Rest/binary>>, Acc) ->
    urldecode(Rest, <<Acc/binary, C>>);
urldecode(<<>>, Acc) ->
    Acc.

hex(C) when C >= $0, C =< $9 -> C - $0;
hex(C) when C >= $a, C =< $f -> C - $a + 10;
hex(C) when C >= $A, C =< $F -> C - $A + 10.
