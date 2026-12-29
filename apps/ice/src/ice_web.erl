%%%-------------------------------------------------------------------
%% @doc GET/HEAD routing and the web interface, aligned to Icecast 2.4.4
%% web/ and fserve.c.
%%
%%   /                    status page (status.xsl)
%%   /status.xsl          HTML status page
%%   /status-json.xsl     JSON of the stats tree, with the fields
%%                        status-json.xsl hides set to null
%%   /server_version.xsl  server id
%%   /auth.xsl            listener-auth login form
%%   /mount.m3u|.xspf|.vclt   playlists
%%   /mount               a live mount (or alias) streams
%%   anything else        a file from webroot when fileserve is 1
%% @end
%%%-------------------------------------------------------------------
-module(ice_web).

-compile({no_auto_import, [get/1, alias/1]}).

-export([handle/5, mount_for_path/1, status_html/0, escape/1, mount_rows/1, mime/1]).

%% Handle a GET or HEAD request.
-spec handle(ice_http:socket(), binary(), binary(), [{binary(), binary()}], binary()) -> ok.
handle(Socket, Method, Path, Headers, Peer) ->
    {P, _Query} = case binary:split(Path, <<"?">>) of
        [A, B] -> {A, B};
        [A] -> {A, <<>>}
    end,
    route(Socket, Method, P, Headers, Peer).

route(Socket, _Method, <<"/">>, _H, _Peer) -> status_page(Socket);
route(Socket, _Method, <<"/status.xsl">>, _H, _Peer) -> status_page(Socket);
route(Socket, _Method, <<"/status-json.xsl">>, _H, _Peer) -> status_json(Socket);
route(Socket, _Method, <<"/server_version.xsl">>, _H, _Peer) ->
    ok = ice_stats:bump(stats_connections),
    page(Socket, <<"Icecast ", (unicode:characters_to_binary(ice_config:get(server_id)))/binary>>);
route(Socket, _Method, <<"/auth.xsl">>, _H, _Peer) ->
    ok = ice_stats:bump(stats_connections),
    page(Socket, auth_form());
route(Socket, Method, P, Headers, Peer) ->
    case resolve(P) of
        {playlist, Mount, Kind} ->
            playlist(Socket, Kind, Mount, Headers);
        {mount, Mount} ->
            ok = ice_stats:bump(listener_connections),
            ice_listen_conn:handle(Socket, Method, Mount, Headers, Peer);
        none ->
            route_missing(Socket, Method, P, Headers, Peer)
    end.

%% ------------------------------------------------------------------
%% Missing mount: on-demand relay, fallback chain, then static file.
%% ------------------------------------------------------------------

route_missing(Socket, Method, Path, Headers, Peer) ->
    Agent = case ice_http:header(Headers, <<"user-agent">>) of
                undefined -> <<"Unknown">>;
                A -> A
            end,
    case ice_relay:wake(alias(Path)) of
        true ->
            wait_and_stream(Socket, Method, Path, Headers, Peer, 20);
        false ->
            case ice_fallback:resolve(alias(Path)) of
                {mount, Dest} ->
                    ok = ice_stats:bump(listener_connections),
                    ice_listen_conn:move_to_new(Socket, Dest, Headers, Peer, Agent);
                {file, File} ->
                    case ice_file_source:ensure(alias(Path), File) of
                        {ok, _} -> ice_listen_conn:handle(Socket, Method, alias(Path), Headers, Peer);
                        _ -> serve_file(Socket, Path)
                    end;
                none ->
                    serve_file(Socket, Path)
            end
    end.

%% Give a woken on-demand relay up to Tries*100ms to attach its mount.
wait_and_stream(Socket, Method, Mount, Headers, Peer, Tries) ->
    case ice_mount:whereis_mount(Mount) of
        undefined when Tries > 0 ->
            receive after 100 -> wait_and_stream(Socket, Method, Mount, Headers, Peer, Tries - 1) end;
        undefined ->
            not_found(Socket);
        _ ->
            ice_listen_conn:handle(Socket, Method, Mount, Headers, Peer)
    end.

not_found(Socket) ->
    ice_http:respond(Socket, <<"404 Not Found">>, [{<<"Content-Type">>, <<"text/plain">>}],
                     <<"No such mountpoint.\n">>).

%% ------------------------------------------------------------------
%% Path resolution
%% ------------------------------------------------------------------

%% Path -> {playlist, Mount, Kind} | {mount, Mount} | none, applying aliases.
resolve(Path) ->
    case suffix(Path) of
        {Kind, Mount} -> {playlist, alias(Mount), Kind};
        none ->
            M = alias(Path),
            case ice_mount:whereis_mount(M) of
                undefined -> none;
                _ -> {mount, M}
            end
    end.

suffix(Path) ->
    lists:foldl(fun({Ext, Kind}, Acc) ->
                        case Acc of
                            none -> strip_suffix(Path, Ext, Kind);
                            _ -> Acc
                        end
                end, none,
                [{<<".m3u">>, m3u}, {<<".xspf">>, xspf}, {<<".vclt">>, vclt}, {<<".pls">>, pls}]).

strip_suffix(Path, Ext, Kind) ->
    L = byte_size(Ext),
    case byte_size(Path) > L andalso binary:part(Path, byte_size(Path) - L, L) =:= Ext of
        true -> {Kind, binary:part(Path, 0, byte_size(Path) - L)};
        false -> none
    end.

%% <alias source="/live" dest="/alias"/>: a request for dest serves source.
%% <alias source="/playlist/live" dest="/live"/>: a request for source
%% serves dest. The reference is connection.c: strcmp(uri, alias->source)
%% rewrites the URI to alias->destination, so the match is on the source and
%% the answer is the destination, not the other way round.
alias(Path) ->
    Aliases = ice_config:get(aliases),
    case [D || {S, D} <- Aliases, unicode:characters_to_binary(S) =:= Path] of
        [Dest | _] -> unicode:characters_to_binary(Dest);
        [] -> Path
    end.

-spec mount_for_path(binary()) -> binary().
mount_for_path(Path) ->
    alias(Path).

%% ------------------------------------------------------------------
%% Static files (fserve.c): webroot, fileserve flag, no escaping webroot.
%% ------------------------------------------------------------------

serve_file(Socket, Path) ->
    case ice_config:get(fileserve) of
        "0" -> not_found(Socket);
        _ ->
            Web = filename:absname(unicode:characters_to_list(maps:get(webroot, ice_config:get(paths), "./web"))),
            Rel = string:trim(binary_to_list(Path), leading, "/"),
            Full = filename:absname(filename:join(Web, Rel)),
            case within(Web, Full) andalso filelib:is_regular(Full) of
                true ->
                    ok = ice_stats:bump(file_connections),
                    {ok, Bin} = file:read_file(Full),
                    ice_http:respond(Socket, <<"200 OK">>,
                                     [{<<"Content-Type">>, mime(Full)}], Bin);
                false ->
                    not_found(Socket)
            end
    end.

%% The normalised path must stay under Webroot. Any ".." segment is
%% rejected outright; absname alone would be enough, but being explicit
%% costs nothing and reads as the rule.
within(Web, Full) ->
    Segments = filename:split(Full),
    not lists:member("..", Segments) andalso lists:prefix(filename:split(Web), Segments).

%% A served file's content type: from the configured mime-types file
%% when it lists the extension, else from the map below, as Icecast's
%% fserve.c falls back to its built-in types.
mime(Path) ->
    case ice_config:get(paths) of
        #{mime_types := File} when File =/= "" ->
            %% the file's answer stands, octet-stream included: mapping
            %% an extension to it is a common way to force a download
            case ice_mime:type(File, Path) of
                undefined -> builtin_mime(Path);
                Type -> Type
            end;
        _ -> builtin_mime(Path)
    end.

builtin_mime(Path) when is_binary(Path) -> builtin_mime(binary_to_list(Path));
builtin_mime(Path) ->
    case string:lowercase(filename:extension(Path)) of
        ".html" -> <<"text/html">>;
        ".htm" -> <<"text/html">>;
        ".css" -> <<"text/css">>;
        ".js" -> <<"application/javascript">>;
        ".png" -> <<"image/png">>;
        ".jpg" -> <<"image/jpeg">>;
        ".jpeg" -> <<"image/jpeg">>;
        ".gif" -> <<"image/gif">>;
        ".ico" -> <<"image/x-icon">>;
        ".txt" -> <<"text/plain">>;
        ".xml" -> <<"text/xml">>;
        ".xsl" -> <<"text/xml">>;
        ".mp3" -> <<"audio/mpeg">>;
        ".ogg" -> <<"application/ogg">>;
        _ -> <<"application/octet-stream">>
    end.

%% ------------------------------------------------------------------
%% Playlists
%% ------------------------------------------------------------------

playlist(Socket, m3u, Mount, Headers) ->
    Url = mount_url(Mount, Headers),
    ice_http:respond(Socket, <<"200 OK">>,
                     [{<<"Content-Type">>, <<"audio/x-mpegurl">>}], [Url, <<"\r\n">>]);
playlist(Socket, pls, Mount, Headers) ->
    Url = mount_url(Mount, Headers),
    ice_http:respond(Socket, <<"200 OK">>, [{<<"Content-Type">>, <<"audio/x-scpls">>}],
                     ["[playlist]\nFile1=", Url, "\nLength1=-1\nVersion=2\n"]);
playlist(Socket, xspf, Mount, Headers) ->
    Url = mount_url(Mount, Headers),
    {Name, Type} = mount_meta(Mount),
    Body = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<playlist version=\"1\" xmlns=\"http://xspf.org/ns/0/\">\n"
            "  <trackList>\n    <track>\n      <location>", Url, "</location>\n",
            "      <title>", escape(Name), "</title>\n",
            case Type of <<>> -> []; _ -> ["      <annotation>", Type, "</annotation>\n"] end,
            "    </track>\n  </trackList>\n</playlist>\n"],
    ice_http:respond(Socket, <<"200 OK">>, [{<<"Content-Type">>, <<"application/xspf+xml">>}], Body);
playlist(Socket, vclt, Mount, Headers) ->
    Url = mount_url(Mount, Headers),
    ice_http:respond(Socket, <<"200 OK">>, [{<<"Content-Type">>, <<"video/x-vclt">>}],
                     ["#EXTM3U\n#EXTINF:-1,", escape(element(1, mount_meta(Mount))), "\n", Url, "\n"]).

mount_url(Mount, Headers) ->
    Host = case ice_http:header(Headers, <<"host">>) of
        undefined -> unicode:characters_to_binary(ice_config:get(hostname));
        H -> H
    end,
    <<"http://", Host/binary, Mount/binary>>.

mount_meta(Mount) ->
    Name = case ice_stats:get({source, Mount}, <<"ice-name">>) of undefined -> Mount; V -> V end,
    Type = case ice_stats:get({source, Mount}, <<"content-type">>) of undefined -> <<>>; T -> T end,
    {Name, Type}.

%% ------------------------------------------------------------------
%% Status pages
%% ------------------------------------------------------------------

status_page(Socket) ->
    ok = ice_stats:bump(stats_connections),
    page(Socket, status_html()).

page(Socket, Body) ->
    ice_http:respond(Socket, <<"200 OK">>,
                     [{<<"Content-Type">>, <<"text/html; charset=utf-8">>}], Body).

status_html() ->
    Xml = iolist_to_binary(ice_stats:icestats()),
    Sources = ice_stats:sources(),
    Mounts = case Sources of
                 [] -> "<p class='empty'>No streams are connected. Check back soon.</p>";
                 _ -> [mount_card(S) || S <- lists:sort(Sources)]
             end,
    ["<!DOCTYPE html>
<html lang='en'><head><meta charset='utf-8'>"
     "<meta name='viewport' content='width=device-width, initial-scale=1'>"
     "<title>Icecast2 Status</title><link rel='stylesheet' href='/style.css'></head>"
     "<body class='status'><header><h1 id='header'>Icecast2 Status</h1>"
     "<a href=''>Refresh</a></header>"
     "<main><h2>Streams <span>", integer_to_binary(length(Sources)), "</span></h2>"
     "<div class='mounts'>", Mounts, "</div></main>"
     "<footer><h2>Server details</h2><dl>",
     status_row("Location", ice_config:get(location)),
     status_row("Admin", ice_config:get(admin)),
     status_row("Server ID", ice_config:get(server_id)),
     "</dl></footer><!-- raw stats: ", integer_to_binary(byte_size(Xml)), " bytes -->"
     "</body></html>"].

mount_card(Mount) ->
    Rows = mount_rows(Mount),
    Title = case proplists:get_value("Currently Playing", Rows) of
                <<>> -> "Track title unavailable";
                T -> T
            end,
    Count = proplists:get_value("Listeners", Rows),
    Label = case Count of <<"1">> -> " listener"; _ -> " listeners" end,
    Path = escape(Mount),
    ["<article class='roundbox'><div class='channel'>"
     "<h3 class='mount'>", Path, "</h3><span>", Count, Label, "</span></div>"
     "<div class='record'><div><small>Currently playing</small>"
     "<p>", Title, "</p></div></div>"
     "<div class='controls'><a class='listen' href=\"", Path, "\" aria-label=\"Listen to ",
     Path, "\">Listen</a><span>", proplists:get_value("Content Type", Rows), "</span></div>"
     "<details><summary>Stream details</summary><dl>",
     [detail_row(K, V) || {K, V} <- Rows, V =/= <<>>,
                          K =/= "Listeners", K =/= "Currently Playing", K =/= "Listen"],
     "</dl></details></article>"].

mount_rows(Mount) ->
    G = fun(K, D) -> case ice_stats:get({source, Mount}, K) of undefined -> D; V -> V end end,
    [{"Stream Name", escape(G(<<"ice-name">>, Mount))},
     {"Stream Description", escape(G(<<"ice-description">>, <<>>))},
     {"Content Type", escape(G(<<"content-type">>, <<>>))},
     {"Mount Started", escape(G(<<"stream_start">>, <<>>))},
     {"Bitrate", escape(G(<<"ice-bitrate">>, <<>>))},
     {"Currently Playing", escape(G(<<"title">>, <<>>))},
     {"Listeners", integer_to_binary(ice_stats:get({listeners, Mount}))},
     {"Listen", ["<a href=\"", escape(Mount), "\">", escape(Mount), "</a>"]}].

status_row(_, undefined) -> [];
status_row(_, <<>>) -> [];
status_row(Key, Value) when is_integer(Value) -> status_row(Key, integer_to_binary(Value));
status_row(Key, Value) -> detail_row(Key, escape(Value)).

detail_row(Key, Value) -> ["<div><dt>", Key, "</dt><dd>", Value, "</dd></div>"].

auth_form() ->
    ["<!DOCTYPE html>\n<html>\n<head>\n<meta charset=\"utf-8\">\n<title>Icecast Streaming Media Server</title>\n"
     "</head>\n<body>\n<h1 id=\"header\">Icecast2 Authentication</h1>\n"
     "<form method=\"get\" action=\"/\">\n"
     "<label for=\"username\">Username:</label><input type=\"text\" name=\"username\" />\n"
     "<label for=\"password\">Password:</label><input type=\"password\" name=\"password\" />\n"
     "<input type=\"submit\" value=\"Login\" />\n</form>\n</body>\n</html>\n"].

%% ------------------------------------------------------------------
%% JSON (web/status-json.xsl): {"icestats": {...}} where source is an
%% object for one source and an array for several; the fields the XSL
%% hides are null.
%% ------------------------------------------------------------------

status_json(Socket) ->
    ok = ice_stats:bump(stats_connections),
    ice_http:respond(Socket, <<"200 OK">>, [{<<"Content-Type">>, <<"application/json">>}],
                     [json:encode(icestats_map())]).

-define(HIDDEN_SOURCE, [<<"max_listeners">>, <<"public">>, <<"source_ip">>, <<"slow_listeners">>,
                        <<"user_agent">>]).
-define(HIDDEN_GLOBAL, [<<"sources">>, <<"clients">>, <<"stats">>, <<"listeners">>]).

icestats_map() ->
    Sources = lists:sort(ice_stats:sources()),
    SourceJson = case Sources of
        [] -> null;
        [One] -> source_map(One);
        Many -> [source_map(M) || M <- Many]
    end,
    Global0 = ice_stats:global_tags(),
    %% Fields status-json.xsl hides from the global block.
    Global = maps:fold(fun(K, V, Acc) ->
                               case lists:member(K, ?HIDDEN_GLOBAL) orelse
                                    binary:match(K, <<"_connections">>) =/= nomatch of
                                   true -> Acc#{K => null};
                                   false -> Acc#{K => json_value(V)}
                               end
                       end, Global0, Global0),
    #{<<"icestats">> => Global#{<<"source">> => SourceJson}}.

source_map(Mount) ->
    Tags = ice_stats:source_tags(Mount),
    maps:fold(fun(K, V, Acc) ->
                      Hidden = lists:member(K, ?HIDDEN_SOURCE) orelse
                               binary:match(K, <<"total_bytes">>) =/= nomatch,
                      case Hidden of
                          true -> Acc#{K => null};
                          false -> Acc#{K => json_value(V)}
                      end
              end, #{}, Tags).

json_value(V) when is_binary(V) ->
    %% Numbers that look numeric stay numbers in the XSL's JSON.
    case string:to_integer(V) of
        {N, <<>>} -> N;
        _ -> V
    end;
json_value(V) when is_integer(V) -> V;
json_value(undefined) -> null.



escape(undefined) -> <<>>;
escape(S) when is_list(S) -> escape(unicode:characters_to_binary(S));
escape(B) when is_binary(B) -> << <<(escape_char(C))/binary>> || <<C>> <= B >>.

escape_char($&) -> <<"&amp;">>;
escape_char($<) -> <<"&lt;">>;
escape_char($>) -> <<"&gt;">>;
escape_char($") -> <<"&quot;">>;
escape_char(C) -> <<C>>.
