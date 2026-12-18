%%%-------------------------------------------------------------------
%% @doc One process per accepted connection. Reads the request and
%% dispatches by method and path: SOURCE/PUT and Shoutcast to the source
%% handler, POST /admin.cgi to the Shoutcast metadata handler, GET/HEAD to
%% the web/listener handler, everything else to an error response.
%% @end
%%%-------------------------------------------------------------------
-module(ice_client).

-export([serve/2]).

%% Props come from the listener: #{port, bind_address, tls, shoutcast_mount}.
-spec serve(ice_http:socket(), map()) -> ok.
serve(Socket, Props) ->
    #{header_timeout := Timeout} = ice_config:get(limits),
    Shoutcast = maps:get(shoutcast_mount, Props, undefined),
    SCMount = case Shoutcast of undefined -> <<>>; _ -> unicode:characters_to_binary(Shoutcast) end,
    try
        ok = ice_stats:bump(connections),
        case ice_http:peername(Socket) of
            {ok, Addr} ->
                case ice_acl:check(Addr) of
                    ok ->
                        ok;
                    {deny, Which} ->
                        ice_log:info("client: ~s rejected by ~p", [inet:ntoa(Addr), Which]),
                        throw(rejected)
                end;
            _ ->
                ok
        end,
        case ice_http:peer(Socket) of
            {ok, Peer} ->
                {Prefix, IsShoutcast} = peek(Socket, Timeout, SCMount),
                dispatch(Socket, Prefix, IsShoutcast, SCMount, Peer, Timeout);
            _ ->
                ok
        end
    catch
        Class:Reason:Stack ->
            ice_log:error("client: ~p:~p~n~p", [Class, Reason, Stack]),
            ok
    after
        ice_http:close(Socket)
    end.

is_admin(Path) ->
    byte_size(Path) >= 7 andalso binary:part(Path, 0, 7) =:= <<"/admin/">>.

method_not_allowed(Socket, #{method := <<"POST">>}) ->
    ice_http:respond(Socket, <<"405 Method Not Allowed">>,
                     [{<<"Allow">>, <<"GET, HEAD, SOURCE, PUT">>}]);
method_not_allowed(Socket, _) ->
    ice_http:respond(Socket, <<"405 Method Not Allowed">>,
                     [{<<"Allow">>, <<"GET, HEAD, SOURCE, PUT">>}]).

%% On a shoutcast-mount listener, a first line that is not an HTTP method
%% is the DSP's password line. Elsewhere every request is HTTP.
peek(Socket, Timeout, SCMount) ->
    case ice_http:recv(Socket, 0, timer:seconds(Timeout)) of
        {ok, First} when SCMount =/= <<>> ->
            IsHttp = lists:any(fun(M) -> binary:match(First, M) =:= {0, byte_size(M)} end,
                               [<<"GET ">>, <<"HEAD ">>, <<"POST ">>, <<"SOURCE ">>, <<"PUT ">>]),
            {First, not IsHttp};
        {ok, First} ->
            {First, false};
        {error, _} ->
            {<<>>, false}
    end.

dispatch(Socket, Prefix, true, SCMount, Peer, _Timeout) ->
    ok = ice_stats:bump(source_total_connections),
    ice_source:shoutcast(Socket, SCMount, Prefix, Peer);
dispatch(Socket, Prefix, false, SCMount, Peer, Timeout) ->
    case ice_http:read_request(Socket, timer:seconds(Timeout), Prefix) of
        {ok, #{method := Method, path := Path, headers := Headers}}
          when Method =:= <<"SOURCE">>; Method =:= <<"PUT">> ->
            ok = ice_stats:bump(source_total_connections),
            ice_source:handle(Socket, Path, Headers, Peer);
        {ok, #{method := <<"POST">>, path := Path, headers := Headers}} = Req ->
            case SCMount =/= <<>> andalso byte_size(Path) >= 10 andalso binary:part(Path, 0, 10) =:= <<"/admin.cgi">> of
                true -> ice_source:admin_cgi(Socket, Path, Headers, Peer, SCMount);
                false -> method_not_allowed(Socket, Req)
            end;
        {ok, #{method := Method, path := Path, headers := Headers}} = Req
          when Method =:= <<"GET">>; Method =:= <<"HEAD">>; Method =:= <<"POST">> ->
            ok = ice_stats:bump(client_connections),
            case is_admin(Path) of
                true -> ice_admin:handle(Socket, Path, Headers, Peer, Method);
                false when Method =:= <<"POST">> -> method_not_allowed(Socket, Req);
                false -> ice_web:handle(Socket, Method, Path, Headers, Peer)
            end;
        {ok, #{method := _}} ->
            method_not_allowed(Socket, #{});
        {error, closed} -> ok;
        {error, timeout} -> ice_http:respond(Socket, <<"408 Request Timeout">>, []);
        {error, too_large} -> ice_http:respond(Socket, <<"431 Request Header Fields Too Large">>, []);
        {error, _} -> ice_http:respond(Socket, <<"400 Bad Request">>, [])
    end.
