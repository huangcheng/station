%%%-------------------------------------------------------------------
%% @doc One process per accepted connection. Reads the request and
%% dispatches by method and path: SOURCE/PUT to the source handler; GET/HEAD
%% on a live mount to a listener; everything else to 404 until the admin
%% and web handlers arrive.
%% @end
%%%-------------------------------------------------------------------
-module(ice_client).

-export([serve/2]).

%% Props come from the listener: #{port, bind, tls, shoutcast_mount}.
-spec serve(ice_http:socket(), map()) -> ok.
serve(Socket, Props) ->
    #{header_timeout := Timeout} = ice_config:get(limits),
    try
        ok = ice_stats:bump(connections),
        case ice_http:peer(Socket) of
            {ok, Peer} ->
                serve_request(Socket, Props, Peer, Timeout);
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

serve_request(Socket, Props, Peer, Timeout) ->
    case ice_http:read_request(Socket, timer:seconds(Timeout)) of
        {ok, #{method := Method, path := Path, headers := Headers}} when Method =:= <<"SOURCE">>;
                                                                        Method =:= <<"PUT">> ->
            ok = ice_stats:bump(source_total_connections),
            ice_source:handle(Socket, Path, Headers, Peer);
        {ok, #{method := Method, path := Path, headers := Headers}}
          when Method =:= <<"GET">>; Method =:= <<"HEAD">> ->
            ok = ice_stats:bump(client_connections),
            ice_web:handle(Socket, Method, Path, Headers, Peer);
        {ok, #{method := _Method}} ->
            ice_http:respond(Socket, <<"405 Method Not Allowed">>,
                             [{<<"Allow">>, <<"GET, HEAD, SOURCE, PUT">>}]);
        {error, closed} ->
            ok;
        {error, timeout} ->
            ice_http:respond(Socket, <<"408 Request Timeout">>, []);
        {error, too_large} ->
            ice_http:respond(Socket, <<"431 Request Header Fields Too Large">>, []);
        {error, _} ->
            ice_http:respond(Socket, <<"400 Bad Request">>, [])
    end.
