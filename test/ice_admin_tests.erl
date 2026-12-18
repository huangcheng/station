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
        {ok, R} = ice_test_helpers:request("GET /admin/killsource?mount=/live", [ice_test_helpers:basic("admin", "hackme")]),
        ?assertMatch(<<"HTTP/1.0 200", _/binary>>, R),
        ?assertNotEqual(nomatch, binary:match(R, <<"<iceresponse>">>)),
        ?assertNotEqual(nomatch, binary:match(R, <<"<return>1</return>">>)),
        ?assertEqual(undefined, ice_mount:whereis_mount(<<"/live">>))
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
