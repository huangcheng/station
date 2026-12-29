%%% /admin/* API, aligned to Icecast 2.4.4 admin.c: iceresponse replies,
%% icestats-shaped listings, admin vs mount credentials.
-module(ice_admin_tests).

-include_lib("eunit/include/eunit.hrl").

stats_requires_admin_test() ->
    ice_test_helpers:with_station([{'admin-password', "secret"}], fun() ->
        ?assertMatch({ok, <<"HTTP/1.0 401", _/binary>>},
                     ice_test_helpers:request("GET /admin/stats", [])),
        ?assertMatch({ok, <<"HTTP/1.0 200", _/binary>>},
                     ice_test_helpers:request("GET /admin/stats", [ice_test_helpers:basic("admin", "secret")])),
        ?assertMatch({ok, <<"HTTP/1.0 401", _/binary>>},
                     ice_test_helpers:request("GET /admin/stats", [ice_test_helpers:basic("admin", "wrong")])),
        %% A 401 carries a Basic challenge.
        {ok, R} = ice_test_helpers:request("GET /admin/stats", []),
        ?assertNotEqual(nomatch, binary:match(R, <<"WWW-Authenticate: Basic">>))
    end).

mount_creds_test() ->
    M = [{'mount-name', "/live"}, {password, "mpw"}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        ?assertMatch({ok, <<"HTTP/1.0 200", _/binary>>},
                     ice_test_helpers:request("GET /admin/metadata?mount=/live&mode=updinfo&song=New",
                                              [ice_test_helpers:basic("source", "mpw")])),
        ?assertMatch({ok, <<"HTTP/1.0 401", _/binary>>},
                     ice_test_helpers:request("GET /admin/stats", [ice_test_helpers:basic("source", "mpw")])),
        ice_test_helpers:await(fun() -> ice_stats:get({source, <<"/live">>}, <<"title">>) end, <<"New">>, 50)
    end).

metadata_title_artist_test() ->
    ice_test_helpers:with_station([{'source-password', "pw"}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, Body} = ice_test_helpers:request(
            "GET /admin/metadata?mount=/live&mode=updinfo&artist=Alice&title=Song", [ice_test_helpers:basic("admin", "hackme")]),
        ?assertMatch(<<"HTTP/1.0 200", _/binary>>, Body),
        ice_test_helpers:await(fun() -> ice_stats:get({source, <<"/live">>}, <<"title">>) end, <<"Song">>, 50),
        ?assertEqual(<<"Alice">>, ice_stats:get({source, <<"/live">>}, <<"artist">>))
    end).

iceresponse_shape_test() ->
    ice_test_helpers:with_station([{'source-password', "pw"}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        Mount = ice_mount:whereis_mount(<<"/live">>),
        ?assert(is_pid(Mount)),
        Ref = monitor(process, Mount),
        {ok, R} = ice_test_helpers:request("GET /admin/killsource?mount=/live", [ice_test_helpers:basic("admin", "hackme")]),
        ?assertMatch(<<"HTTP/1.0 200", _/binary>>, R),
        ?assertNotEqual(nomatch, binary:match(R, <<"<iceresponse>">>)),
        ?assertNotEqual(nomatch, binary:match(R, <<"<return>1</return>">>)),
        %% The registry consumes its own DOWN notification asynchronously.
        receive
            {'DOWN', Ref, process, Mount, shutdown} -> ok
        after 2000 -> error(mount_still_alive)
        end,
        ok = ice_test_helpers:await(fun() -> ice_mount:whereis_mount(<<"/live">>) end,
                                    undefined, 50)
    end).

listclients_shape_test() ->
    ice_test_helpers:with_station([{'source-password', "pw"}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, _L} = ice_test_helpers:listen(<<"/live">>),
        {ok, R} = ice_test_helpers:request("GET /admin/listclients?mount=/live", [ice_test_helpers:basic("admin", "hackme")]),
        ?assertNotEqual(nomatch, binary:match(R, <<"<source mount=\"/live\">">>)),
        ?assertNotEqual(nomatch, binary:match(R, <<"<Listeners>1</Listeners>">>)),
        ?assertNotEqual(nomatch, binary:match(R, <<"<IP>127.0.0.1</IP>">>)),
        ?assertNotEqual(nomatch, binary:match(R, <<"<ID>1</ID>">>))
    end).

listmounts_shape_test() ->
    M = [{'mount-name', "/live"}, {'fallback-mount', "/fb"}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, R} = ice_test_helpers:request("GET /admin/listmounts", [ice_test_helpers:basic("admin", "hackme")]),
        ?assertNotEqual(nomatch, binary:match(R, <<"<source mount=\"/live\">">>)),
        ?assertNotEqual(nomatch, binary:match(R, <<"<fallback>/fb</fallback>">>)),
        ?assertNotEqual(nomatch, binary:match(R, <<"<listeners>0</listeners>">>))
    end).

kill_and_move_test() ->
    ice_test_helpers:with_station([{'source-password', "pw"}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/a">>, #{}),
        {ok, _} = ice_test_helpers:source(<<"/b">>, #{}),
        {ok, L} = ice_test_helpers:listen(<<"/a">>),
        Admin = [ice_test_helpers:basic("admin", "hackme")],
        {ok, R1} = ice_test_helpers:request("GET /admin/moveclients?mount=/a&destination=/b", Admin),
        ?assertMatch(<<"HTTP/1.0 200", _/binary>>, R1),
        ice_test_helpers:await(fun() -> ice_stats:get({listeners, <<"/b">>}) end, 1, 50),
        ?assertEqual(0, ice_stats:get({listeners, <<"/a">>})),
        %% Destination without a source: return 0.
        {ok, R2} = ice_test_helpers:request("GET /admin/moveclients?mount=/b&destination=/none", Admin),
        ?assertNotEqual(nomatch, binary:match(R2, <<"<return>0</return>">>)),
        {ok, R3} = ice_test_helpers:request("GET /admin/killclient?mount=/b&id=1", Admin),
        ?assertNotEqual(nomatch, binary:match(R3, <<"<return>1</return>">>)),
        ice_test_helpers:await(fun() -> ice_stats:get(listeners) end, 0, 50),
        gen_tcp:close(L)
    end).

streamlist_test() ->
    ice_test_helpers:with_station([{'source-password', "pw"}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/x">>, #{}),
        {ok, _} = ice_test_helpers:source(<<"/y">>, #{<<"ice-public">> => <<"0">>}),
        {ok, R} = ice_test_helpers:request("GET /admin/streamlist", [ice_test_helpers:basic("relay", "hackme")]),
        ?assertMatch(<<"HTTP/1.0 200", _/binary>>, R),
        {ok, _, _, Body} = ice_test_helpers:request_full("GET /admin/streamlist", [ice_test_helpers:basic("relay", "hackme")]),
        Lines = [L || L <- binary:split(Body, <<"\n">>, [global, trim_all]), L =/= <<>>],
        ?assertEqual([<<"/x">>, <<"/y">>], lists:sort(Lines))
    end).

manageauth_test() ->
    File = ice_test_helpers:tmpfile("htpasswd"),
    Auth = [{type, "htpasswd"}, {option, [{name, "filename"}, {value, File}]}],
    M = [{'mount-name', "/live"}, {authentication, Auth}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        Admin = [ice_test_helpers:basic("admin", "hackme")],
        {ok, R1} = ice_test_helpers:request("GET /admin/manageauth?mount=/live&action=add&username=alice&password=s3cret", Admin),
        ?assertNotEqual(nomatch, binary:match(R1, <<"<return>1</return>">>)),
        {ok, R2} = ice_test_helpers:request("GET /admin/manageauth?mount=/live&action=list", Admin),
        ?assertNotEqual(nomatch, binary:match(R2, <<"alice">>)),
        {ok, R3} = ice_test_helpers:request("GET /admin/manageauth?mount=/live&action=delete&username=alice", Admin),
        ?assertNotEqual(nomatch, binary:match(R3, <<"<return>1</return>">>))
    end).

%% /admin/buildm3u, as Icecast's: an attachment with the mount's URL and
%% the credentials to listen with. The reference is admin.c:745-780.
buildm3u_test() ->
    Ms = [{mount, [{'mount-name', "/secret"}, {hidden, "1"}]}],
    ice_test_helpers:with_station([{'admin-password', "secret"} | Ms], fun() ->
        Admin = [ice_test_helpers:basic("admin", "secret")],
        {ok, R} = ice_test_helpers:request(
                    "GET /admin/buildm3u?mount=/live&username=alice&password=pw", Admin),
        ?assertNotEqual(nomatch, binary:match(R, <<"200 OK">>)),
        ?assertNotEqual(nomatch, binary:match(R, <<"audio/x-mpegurl">>)),
        ?assertNotEqual(nomatch, binary:match(R, <<"filename=listen.m3u">>)),
        Port = integer_to_binary(ice_listener:port()),
        Host = unicode:characters_to_binary(ice_config:get(hostname)),
        Want = <<"http://alice:pw@", Host/binary, ":", Port/binary, "/live\r\n">>,
        ?assertNotEqual(nomatch, binary:match(R, Want)),
        %% a hidden mount's m3u builds: the admin API lists hidden mounts
        {ok, H} = ice_test_helpers:request(
                    "GET /admin/buildm3u?mount=/secret&username=alice&password=pw", Admin),
        ?assertNotEqual(nomatch, binary:match(H, <<"200 OK">>)),
        ?assertNotEqual(nomatch, binary:match(H, <<"/secret">>))
    end).

%% COMMAND_REQUIRE: a missing parameter is a 400, not a 500.
buildm3u_requires_its_parameters_test() ->
    ice_test_helpers:with_station([], fun() ->
        Admin = [ice_test_helpers:basic("admin", "hackme")],
        {ok, NoMount} = ice_test_helpers:request("GET /admin/buildm3u?username=u&password=p", Admin),
        ?assertNotEqual(nomatch, binary:match(NoMount, <<"400">>)),
        {ok, NoUser} = ice_test_helpers:request("GET /admin/buildm3u?mount=/x&password=p", Admin),
        ?assertNotEqual(nomatch, binary:match(NoUser, <<"400">>)),
        {ok, NoPass} = ice_test_helpers:request("GET /admin/buildm3u?mount=/x&username=u", Admin),
        ?assertNotEqual(nomatch, binary:match(NoPass, <<"400">>)),
        %% and it is not open to the world
        {ok, Anon} = ice_test_helpers:request("GET /admin/buildm3u?mount=/x&username=u&password=p", []),
        ?assertNotEqual(nomatch, binary:match(Anon, <<"401">>))
    end).
