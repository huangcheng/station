%%% Web interface and file serving, aligned to Icecast 2.4.4 web/ and
%%% fserve.c: status.xsl, status-json.xsl (with its hidden fields),
%%% auth.xsl, .xspf/.vclt/.m3u playlists, static files from webroot.
-module(ice_web_tests).

-include_lib("eunit/include/eunit.hrl").

status_json_test() ->
    ice_test_helpers:with_station([{'source-password', "pw"}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{<<"name">> => <<"N">>}),
        {ok, Body} = ice_test_helpers:get_body("/status-json.xsl"),
        ?assertMatch(<<"HTTP/1.0 200 OK", _/binary>>, Body),
        Json = body_of(Body),
        #{<<"icestats">> := #{<<"source">> := Source}} = decode(Json),
        ?assertEqual(<<"/live">>, maps:get(<<"mount">>, Source)),
        ?assertEqual(<<"N">>, maps:get(<<"server_name">>, Source)),
        %% Fields status-json.xsl hides.
        ?assertEqual(null, maps:get(<<"source_ip">>, Source, hidden)),
        ?assertEqual(null, maps:get(<<"user_agent">>, Source, hidden))
    end).

status_json_single_source_is_object_test() ->
    ice_test_helpers:with_station([{'source-password', "pw"}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/a">>, #{}),
        {ok, Body} = ice_test_helpers:get_body("/status-json.xsl"),
        #{<<"icestats">> := #{<<"source">> := S}} = decode(body_of(Body)),
        ?assertEqual(<<"/a">>, maps:get(<<"mount">>, S)),
        %% With one source, "source" is an object, not a one-element array.
        ?assert(is_map(S))
    end).

status_json_two_sources_is_array_test() ->
    ice_test_helpers:with_station([{'source-password', "pw"}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/a">>, #{}),
        {ok, _} = ice_test_helpers:source(<<"/b">>, #{}),
        {ok, Body} = ice_test_helpers:get_body("/status-json.xsl"),
        #{<<"icestats">> := #{<<"source">> := Sources}} = decode(body_of(Body)),
        ?assertEqual([<<"/a">>, <<"/b">>], lists:sort([maps:get(<<"mount">>, S) || S <- Sources]))
    end).

status_page_test() ->
    ice_test_helpers:with_station([], fun() ->
        {ok, Body} = ice_test_helpers:get_body("/status.xsl"),
        ?assertNotEqual(nomatch, binary:match(Body, <<"Icecast2 Status">>)),
        ?assertNotEqual(nomatch, binary:match(Body, <<"Earth">>)),
        ?assertNotEqual(nomatch, binary:match(Body, <<"icemaster@radio.example.com">>))
    end).

root_serves_status_test() ->
    ice_test_helpers:with_station([], fun() ->
        {ok, Body} = ice_test_helpers:get_body("/"),
        ?assertNotEqual(nomatch, binary:match(Body, <<"Icecast2 Status">>))
    end).

server_version_test() ->
    ice_test_helpers:with_station([], fun() ->
        {ok, Body} = ice_test_helpers:get_body("/server_version.xsl"),
        ?assertNotEqual(nomatch, binary:match(Body, <<"Icecast 2.4.1">>))
    end).

auth_page_test() ->
    ice_test_helpers:with_station([], fun() ->
        {ok, Body} = ice_test_helpers:get_body("/auth.xsl"),
        ?assertNotEqual(nomatch, binary:match(Body, <<"form">>))
    end).

xspf_playlist_test() ->
    ice_test_helpers:with_station([{'source-password', "pw"}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, Body} = ice_test_helpers:get_body("/live.xspf"),
        ?assertNotEqual(nomatch, binary:match(Body, <<"application/xspf+xml">>)),
        ?assertNotEqual(nomatch, binary:match(Body, <<"<track>">>)),
        ?assertNotEqual(nomatch, binary:match(Body, <<"/live</location>">>))
    end).

vclt_playlist_test() ->
    ice_test_helpers:with_station([{'source-password', "pw"}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, Body} = ice_test_helpers:get_body("/live.vclt"),
        ?assertNotEqual(nomatch, binary:match(Body, <<"video/x-vclt">>)),
        ?assertNotEqual(nomatch, binary:match(Body, <<"#EXTM3U">>))
    end).

fileserve_test() ->
    ice_test_helpers:with_station([{web_files, [{"t.txt", <<"hello">>}]}], fun() ->
        {ok, Body} = ice_test_helpers:get_body("/t.txt"),
        ?assertNotEqual(nomatch, binary:match(Body, <<"Content-Type: text/plain">>)),
        ?assertNotEqual(nomatch, binary:match(Body, <<"hello">>))
    end).

fileserve_traversal_test() ->
    ice_test_helpers:with_station([], fun() ->
        {ok, Body} = ice_test_helpers:get_body("/../icecast.xml"),
        ?assertMatch(<<"HTTP/1.0 404", _/binary>>, Body)
    end).

fileserve_off_test() ->
    ice_test_helpers:with_station([{fileserve, "0"}, {web_files, [{"t.txt", <<"hello">>}]}], fun() ->
        ?assertMatch({ok, <<"HTTP/1.0 404", _/binary>>}, ice_test_helpers:get_body("/t.txt")),
        %% The status pages still work with fileserve off.
        ?assertMatch({ok, <<"HTTP/1.0 200", _/binary>>}, ice_test_helpers:get_body("/status.xsl"))
    end).

%% --- helpers ---

body_of(Response) ->
    case binary:split(Response, <<"\r\n\r\n">>) of
        [_, B] -> B;
        [R] -> R
    end.

decode(Json) ->
    %% The JSON decoder in OTP expects a binary; strip whitespace.
    try json:decode(Json) catch _:_ -> json:decode(string:trim(Json)) end.
