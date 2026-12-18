%%%-------------------------------------------------------------------
%% @doc GET/HEAD routing: a live mount (or alias) streams via
%% ice_listen_conn; `.m3u` serves a playlist; everything else is 404 until
%% Plan 3 adds the status and admin pages and static files.
%% @end
%%%-------------------------------------------------------------------
-module(ice_web).

-compile({no_auto_import, [alias/1]}).

-export([handle/5, mount_for_path/1, m3u/3]).

%% Handle a GET or HEAD request.
-spec handle(ice_http:socket(), binary(), binary(), [{binary(), binary()}], binary()) -> ok.
handle(Socket, Method, Path, Headers, Peer) ->
    P = case binary:split(Path, <<"?">>) of
        [Path0, _] -> Path0;
        [Path0] -> Path0
    end,
    case resolve(P) of
        {m3u, Mount} ->
            m3u(Socket, Mount, Headers);
        {mount, Mount} ->
            ok = ice_stats:bump(listener_connections),
            ice_listen_conn:handle(Socket, Method, Mount, Headers, Peer);
        none ->
            route_missing(Socket, Method, P, Headers, Peer)
    end,
    ok.

%% No live mount at this path: an on-demand relay, else the fallback chain.
route_missing(Socket, Method, Path, Headers, Peer) ->
    case ice_relay:wake(Path) of
        true ->
            wait_and_stream(Socket, Method, Path, Headers, Peer, 20);
        false ->
            case ice_fallback:resolve(Path) of
                {mount, Dest} ->
                    ice_stats:bump(listener_connections),
                    ice_listen_conn:move_to_new(Socket, Dest, Headers);
                {file, Path_} ->
                    case ice_file_source:ensure(Path, Path_) of
                        {ok, _} -> handle(Socket, Method, Path, Headers, Peer);
                        _ -> not_found(Socket)
                    end;
                none ->
                    not_found(Socket)
            end
    end.

not_found(Socket) ->
    ice_http:respond(Socket, <<"404 Not Found">>, [{<<"Content-Type">>, <<"text/plain">>}],
                     <<"No such mountpoint.\n">>).

%% Give a woken on-demand relay up to Tries*100ms to attach its mount.
wait_and_stream(Socket, Method, Mount, Headers, Peer, Tries) ->
    case ice_mount:whereis_mount(Mount) of
        undefined when Tries > 0 ->
            receive after 100 -> wait_and_stream(Socket, Method, Mount, Headers, Peer, Tries - 1) end;
        undefined ->
            ice_http:respond(Socket, <<"404 Not Found">>, [{<<"Content-Type">>, <<"text/plain">>}],
                             <<"No such mountpoint.\n">>);
        _ ->
            ice_listen_conn:handle(Socket, Method, Mount, Headers, Peer)
    end.

%% Path -> {m3u, Mount} | {mount, Mount} | none, applying aliases.
resolve(Path) ->
    case binary:split(Path, <<".m3u">>) of
        [Mount, <<>>] -> {m3u, alias(Mount)};
        _ ->
            M = alias(Path),
            case ice_mount:whereis_mount(M) of
                undefined -> none;
                _ -> {mount, M}
            end
    end.

%% <alias source="/live" dest="/alias"/>: a request for dest serves source.
alias(Path) ->
    Aliases = ice_config:get(aliases),
    case [S || {S, D} <- Aliases, unicode:characters_to_binary(D) =:= Path] of
        [Source | _] -> unicode:characters_to_binary(Source);
        [] -> Path
    end.

-spec mount_for_path(binary()) -> binary().
mount_for_path(Path) ->
    alias(Path).

%% A one-line playlist pointing at the mount's absolute URL.
m3u(Socket, Mount, Headers) ->
    Host = case ice_http:header(Headers, <<"host">>) of
        undefined -> unicode:characters_to_binary(ice_config:get(hostname));
        H -> H
    end,
    Url = <<"http://", Host/binary, Mount/binary, "\r\n">>,
    ice_http:respond(Socket, <<"200 OK">>,
                     [{<<"Content-Type">>, <<"audio/x-mpegurl">>}], Url).
