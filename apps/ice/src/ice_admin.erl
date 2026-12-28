%%%-------------------------------------------------------------------
%% @doc The /admin/* API, aligned to Icecast 2.4.4 admin.c. Mount-specific
%% functions accept the admin credentials or the mount's own; general
%% functions (stats, listmounts, streamlist) accept admin, relay, or
%% mount credentials as the source does. Action replies are
%% <iceresponse><message>..</message><return>1|0</return></iceresponse>;
%% listings are <icestats>-rooted XML.
%% @end
%%%-------------------------------------------------------------------
-module(ice_admin).

-export([handle/5, check_admin/2, check_source/3, check_relay/1]).

%% Handle a GET/POST under /admin/. Path includes the query.
-spec handle(ice_http:socket(), binary(), [{binary(), binary()}], binary(), binary()) -> ok.
handle(Socket, Path, Headers, _Peer, _Method) ->
    {P, Q} = split(Path),
    Query = ice_http:parse_query(Q),
    Mount = proplists:get_value(<<"mount">>, Query, <<>>),
    case authorise(P, Mount, Headers) of
        ok -> route(Socket, P, Query, Mount);
        {error, Status} -> ice_http:respond(Socket, Status, [challenge()], <<>>)
    end.

split(Path) ->
    case binary:split(Path, <<"?">>) of
        [P, Q] -> {P, Q};
        [P] -> {P, <<>>}
    end.

challenge() ->
    {<<"WWW-Authenticate">>, <<"Basic realm=\"Icecast2\"">>}.

%% ------------------------------------------------------------------
%% Authorisation, per admin.c: mount-specific commands accept admin or
%% mount creds; general commands require admin (streamlist also relay).
%% ------------------------------------------------------------------

authorise(<<"/admin/streamlist">>, _, Headers) ->
    streamlist_auth(Headers);
authorise(<<"/admin/streamlist.txt">>, _, Headers) ->
    streamlist_auth(Headers);
authorise(<<"/admin/", _/binary>> = P, Mount, Headers) when Mount =/= <<>>,
             P =:= <<"/admin/listclients">>; P =:= <<"/admin/moveclients">>;
             P =:= <<"/admin/killclient">>; P =:= <<"/admin/killsource">>;
             P =:= <<"/admin/fallbacks">>; P =:= <<"/admin/metadata">>;
             P =:= <<"/admin/updatemetadata">>; P =:= <<"/admin/manageauth">>;
             P =:= <<"/admin/buildm3u">>;
             P =:= <<"/admin/stats">> ->
    check_admin(Headers, {mount, Mount});
authorise(<<"/admin/", _/binary>>, _Mount, Headers) ->
    check_admin(Headers, general).

-spec check_admin([{binary(), binary()}], general | {mount, binary()}) -> ok | {error, binary()}.
check_admin(Headers, Scope) ->
    case ice_http:basic_auth(Headers) of
        undefined -> {error, <<"401 Unauthorized">>};
        Creds ->
            Auth = ice_config:get(auth),
            Admin = {unicode:characters_to_binary(maps:get(admin_user, Auth, "admin")),
                     unicode:characters_to_binary(maps:get(admin_password, Auth, ""))},
            MountCreds = case Scope of
                {mount, M} -> mount_creds(M);
                general -> undefined
            end,
            Accepted = case {Scope, MountCreds} of
                {general, _} -> [Admin];
                {{mount, _}, undefined} -> [Admin];
                {{mount, _}, MC} -> [Admin, MC]
            end,
            case lists:member(Creds, Accepted) of
                true -> ok;
                false -> {error, <<"401 Unauthorized">>}
            end
    end.

streamlist_auth(Headers) ->
    case check_relay(Headers) of
        ok -> ok;
        _ -> check_admin(Headers, general)
    end.

check_relay(Headers) ->
    %% The username is the station's <relay-user>, "relay" by default, as
    %% the relay client sends it.
    User = unicode:characters_to_binary(maps:get(relay_user, ice_config:get(auth), "relay")),
    case ice_http:basic_auth(Headers) of
        {U, Pass} when U =:= User ->
            Expected = unicode:characters_to_binary(maps:get(relay_password, ice_config:get(auth), "")),
            case Pass =:= Expected of
                true -> ok;
                false -> {error, <<"401 Unauthorized">>}
            end;
        _ ->
            {error, <<"401 Unauthorized">>}
    end.

mount_creds(Mount) ->
    case ice_config:mount(Mount) of
        {ok, M} when is_map_key(password, M) ->
            U = case maps:get(username, M, undefined) of
                undefined -> <<"source">>;
                Name -> unicode:characters_to_binary(Name)
            end,
            {U, unicode:characters_to_binary(maps:get(password, M))};
        _ ->
            undefined
    end.

%% Source-side auth for metadata updates from a source client.
-spec check_source(binary(), [{binary(), binary()}], boolean()) -> ok | {error, binary()}.
check_source(Mount, Headers, Admin) ->
    case ice_http:basic_auth(Headers) of
        undefined -> {error, <<"401 Unauthorized">>};
        Creds ->
            Accepted = [C || C <- [mount_creds(Mount), global_source(), admin_creds()], C =/= undefined],
            case lists:member(Creds, Accepted) orelse (Admin andalso lists:member(Creds, [admin_creds()])) of
                true -> ok;
                false -> {error, <<"401 Unauthorized">>}
            end
    end.

global_source() ->
    Auth = ice_config:get(auth),
    {<<"source">>, unicode:characters_to_binary(maps:get(source_password, Auth, ""))}.

admin_creds() ->
    Auth = ice_config:get(auth),
    {unicode:characters_to_binary(maps:get(admin_user, Auth, "admin")),
     unicode:characters_to_binary(maps:get(admin_password, Auth, ""))}.

%% ------------------------------------------------------------------
%% Routing
%% ------------------------------------------------------------------

route(Socket, <<"/admin/stats">>, _Q, _M) ->
    xml_response(Socket, <<"200 OK">>, ice_stats:icestats(hidden));
route(Socket, <<"/admin/listmounts">>, _Q, _M) ->
    xml_response(Socket, <<"200 OK">>, listmounts());
route(Socket, <<"/admin/listclients">>, _Q, Mount) ->
    xml_response(Socket, <<"200 OK">>, listclients(Mount));
route(Socket, <<"/admin/streamlist">>, _Q, _M) -> streamlist(Socket);
route(Socket, <<"/admin/streamlist.txt">>, _Q, _M) -> streamlist(Socket);
route(Socket, <<"/admin/buildm3u">>, Q, Mount) -> buildm3u(Socket, Q, Mount);

route(Socket, <<"/admin/metadata">>, Q, Mount) ->
    Upd = proplists:get_value(<<"mode">>, Q, <<"updinfo">>),
    case Upd of
        <<"updinfo">> ->
            Title = proplists:get_value(<<"title">>, Q, proplists:get_value(<<"song">>, Q, <<>>)),
            Artist = proplists:get_value(<<"artist">>, Q, <<>>),
            Charset = proplists:get_value(<<"charset">>, Q, <<>>),
            update_metadata(Socket, Mount, Title, Artist, Charset);
        <<"updateintro">> ->
            ok_response(Socket, <<>>);
        _ ->
            ice_http:respond(Socket, <<"400 Bad Request">>, [], <<"Unknown mode.\n">>)
    end;
route(Socket, <<"/admin/updatemetadata">>, Q, Mount) ->
    Title = proplists:get_value(<<"title">>, Q, proplists:get_value(<<"song">>, Q, <<>>)),
    Artist = proplists:get_value(<<"artist">>, Q, <<>>),
    update_metadata(Socket, Mount, Title, Artist, <<>>);
route(Socket, <<"/admin/fallbacks">>, Q, Mount) ->
    Fallback = proplists:get_value(<<"fallback">>, Q, <<>>),
    ice_mount:set_fallback(Mount, Fallback),
    ok_response(Socket, <<"Fallback set">>);
route(Socket, <<"/admin/moveclients">>, Q, Mount) ->
    Dest = proplists:get_value(<<"destination">>, Q, <<>>),
    case ice_mount:whereis_mount(Dest) of
        undefined ->
            ice_log:warning("admin: moveclients ~ts -> ~ts: destination not found", [Mount, Dest]),
            fail_response(Socket, <<"Destination does not exist">>);
        _ ->
            ice_mount:move_listeners(Mount, Dest),
            ok_response(Socket, <<"Moved listeners">>)
    end;
route(Socket, <<"/admin/killclient">>, Q, Mount) ->
    Id = proplists:get_value(<<"id">>, Q, <<>>),
    case ice_mount:kill_listener(Mount, Id) of
        ok -> ok_response(Socket, <<"Listener removed">>);
        error -> fail_response(Socket, <<"Listener not found">>)
    end;
route(Socket, <<"/admin/killsource">>, _Q, Mount) ->
    case ice_mount:whereis_mount(Mount) of
        undefined -> fail_response(Socket, <<"Mount does not exist">>);
        _ -> ice_mount:detach(Mount), ok_response(Socket, <<"Source removed">>)
    end;
route(Socket, <<"/admin/manageauth">>, Q, Mount) ->
    manageauth(Socket, Mount, Q);
route(Socket, _P, _Q, _M) ->
    ice_http:respond(Socket, <<"400 Bad Request">>, [], <<"Unknown admin command.\n">>).

%% /admin/buildm3u, as Icecast's admin.c:745-780: an attachment with the
%% mount's URL and the credentials to listen with. COMMAND_REQUIRE on a
%% missing parameter is a 400.
-spec buildm3u(gen_tcp:socket(), [{binary(), binary()}], binary()) -> ok.
buildm3u(Socket, Q, Mount) ->
    User = proplists:get_value(<<"username">>, Q),
    Pass = proplists:get_value(<<"password">>, Q),
    case {Mount, User, Pass} of
        {<<>>, _, _} -> bad_request(Socket, <<"mount is required">>);
        {_, undefined, _} -> bad_request(Socket, <<"username is required">>);
        {_, _, undefined} -> bad_request(Socket, <<"password is required">>);
        _ ->
            Host = unicode:characters_to_binary(ice_config:get(hostname)),
            Port = integer_to_binary(ice_listener:port()),
            Body = ["http://", User, ":", Pass, "@", Host, ":", Port, Mount, "\r\n"],
            ice_http:respond(Socket, <<"200 OK">>,
                             [{<<"Content-Type">>, <<"audio/x-mpegurl">>},
                              {<<"Content-Disposition">>, <<"attachment; filename=listen.m3u">>}], Body)
    end.

bad_request(Socket, Why) ->
    ice_http:respond(Socket, <<"400 Bad Request">>, [], [Why, <<"\n">>]).

streamlist(Socket) ->
    %% A relay master polls this to choose what to mirror: a hidden
    %% mount must not be mirrored, or it would be public on every peer.
    Body = [[M, <<"\n">>] || M <- lists:sort(ice_stats:sources())],
    ice_http:respond(Socket, <<"200 OK">>, [{<<"Content-Type">>, <<"text/plain">>}], Body).

update_metadata(Socket, Mount, Title, Artist, Charset) ->
    case ice_mount:whereis_mount(Mount) of
        undefined ->
            fail_response(Socket, <<"Mount does not exist">>);
        _ ->
            Decoded = case Charset of
                <<>> -> Title;
                _ -> iconv(Title, Charset)
            end,
            case Decoded of
                {error, _} -> fail_response(Socket, <<"Unsupported charset">>);
                _ ->
                    ice_mount:set_title(Mount, Decoded),
                    case Artist of <<>> -> ok; _ -> ice_stats:source_set(Mount, <<"artist">>, Artist) end,
                    ok_response(Socket, <<"Metadata updated">>)
            end
    end.

%% charset= names a Latin-1 or UTF-8 source for the song title.
iconv(Title, Charset) ->
    IsUtf8 = fun(C) -> C =:= <<"utf-8">> orelse C =:= <<"utf8">> end,
    IsLatin1 = fun(C) -> lists:member(C, [<<"iso-8859-1">>, <<"latin1">>, <<"iso8859-1">>]) end,
    Lower = string:lowercase(Charset),
    case {IsUtf8(Lower), IsLatin1(Lower)} of
        {true, _} -> Title;
        {_, true} -> unicode:characters_to_binary(Title, latin1, utf8);
        _ -> {error, {unsupported_charset, Lower}}
    end.

manageauth(Socket, Mount, Q) ->
    Action = proplists:get_value(<<"action">>, Q, <<"list">>),
    User = proplists:get_value(<<"username">>, Q, <<>>),
    Pass = proplists:get_value(<<"password">>, Q, <<>>),
    case ice_auth:mount(Mount) of
        {error, no_auth} ->
            fail_response(Socket, <<"Mount has no authenticator">>);
        {ok, Auth} ->
            Result = case Action of
                <<"add">> when User =/= <<>>, Pass =/= <<>> -> ice_auth:add_user(Auth, User, Pass);
                <<"delete">> when User =/= <<>> -> ice_auth:delete_user(Auth, User);
                <<"list">> -> {ok, ice_auth:list_users(Auth)};
                _ -> {error, bad_request}
            end,
            case Result of
                {ok, Users} when is_list(Users) ->
                    Doc = xml_response_body(<<"icestats">>,
                        [<<"<users>">>,
                         [["<user>", U, "</user>"] || U <- Users],
                         <<"</users>">>]),
                    xml_response(Socket, <<"200 OK">>, Doc);
                ok ->
                    ok_response(Socket, <<"User updated">>);
                {error, _} ->
                    fail_response(Socket, <<"Action failed">>)
            end
    end.

%% ------------------------------------------------------------------
%% XML bodies
%% ------------------------------------------------------------------

ok_response(Socket, Msg) ->
    xml_response(Socket, <<"200 OK">>, xml_response_body(<<"iceresponse">>,
        [["<message>", escape(Msg), "</message><return>1</return>"]])).

fail_response(Socket, Msg) ->
    xml_response(Socket, <<"200 OK">>, xml_response_body(<<"iceresponse">>,
        [["<message>", escape(Msg), "</message><return>0</return>"]])).

xml_response(Socket, Status, Body) ->
    ice_http:respond(Socket, Status, [{<<"Content-Type">>, <<"text/xml; charset=utf-8">>}],
                     [<<"<?xml version=\"1.0\"?>">>, Body]).

xml_response_body(Root, Children) ->
    [<<"<">>, Root, <<">">>, Children, <<"</">>, Root, <<">">>].

%% Each listener's own IP and user agent, as the docs' listclients shows;
%% in a cluster they may be on another node than the mount.
listclients(Mount) ->
    Listeners = ice_mount:listeners(Mount),
    Items = [["<listener><IP>", escape(Peer), "</IP><UserAgent>", escape(Agent), "</UserAgent><Connected>",
              integer_to_binary(Secs), "</Connected><ID>", integer_to_binary(Id),
              "</ID></listener>"] || {Id, Peer, Agent, Secs} <- Listeners],
    xml_response_body(<<"icestats">>,
        [["<source mount=\"", escape(Mount), "\"><Listeners>",
          integer_to_binary(length(Listeners)), "</Listeners>"], Items, ["</source>"]]).

listmounts() ->
    Items = [["<source mount=\"", escape(M), "\">",
              "<fallback>", escape(fallback(M)), "</fallback>",
              "<listeners>", integer_to_binary(ice_stats:get({listeners, M})), "</listeners>",
              "<Connected>", integer_to_binary(connected_secs(M)), "</Connected>",
              "<content-type>", escape(ice_stats:get({source, M}, <<"content-type">>)), "</content-type>",
              "</source>"] || M <- lists:sort(ice_stats:all_sources())],
    xml_response_body(<<"icestats">>, Items).

fallback(M) ->
    case ice_config:mount(M) of
        {ok, #{fallback_mount := F}} -> unicode:characters_to_binary(F);
        _ -> <<>>
    end.

connected_secs(Mount) ->
    Started = ice_stats:get({stream_start, Mount}),
    case Started of
        _ when is_binary(Started), Started =/= <<>> -> 0;
        _ -> 0
    end.

escape(B) when is_binary(B) ->
    << <<(case C of $& -> <<"&amp;">>; $< -> <<"&lt;">>; $> -> <<"&gt;">>; $" -> <<"&quot;">>;
              _ -> <<C>> end)/binary>> || <<C>> <= B >>;
escape(S) when is_list(S) -> escape(unicode:characters_to_binary(S));
escape(undefined) -> <<>>.
