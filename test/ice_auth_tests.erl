%%% Listener and source authentication: htpasswd and URL, aligned to
%%% Icecast 2.4.4 auth_htpasswd.c and auth_url.c.
-module(ice_auth_tests).

-include_lib("eunit/include/eunit.hrl").

-export([listen_once/1]).

%% One GET on /live with extra header lines; returns the response head.
listen_once(ExtraHeaders) ->
    {ok, S} = ice_test_helpers:connect(),
    ok = gen_tcp:send(S, ["GET /live HTTP/1.1\r\nHost: x\r\n", ExtraHeaders, "\r\n\r\n"]),
    R = gen_tcp:recv(S, 0, 2000),
    gen_tcp:close(S),
    R.

htpasswd_test() ->
    File = ice_test_helpers:tmpfile("htpasswd"),
    Auth = [{type, "htpasswd"}, {option, [{name, "filename"}, {value, File}]},
            {option, [{name, "allow_duplicate_users"}, {value, "0"}]}],
    M = [{'mount-name', "/live"}, {authentication, Auth}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        ok = ice_auth:add_user(#{type => htpasswd, options => #{filename => File}}, <<"alice">>, <<"s3cret">>),
        ok = gen_tcp:send(S, <<"audio">>),
        Alice = "Authorization: Basic " ++ binary_to_list(ice_test_helpers:b64("alice:s3cret")),
        ?assertMatch({ok, <<"HTTP/1.0 200 OK", _/binary>>}, listen_once(Alice)),
        ?assertMatch({ok, <<"HTTP/1.0 401", _/binary>>},
                     listen_once("Authorization: Basic " ++ binary_to_list(ice_test_helpers:b64("alice:wrong")))),
        ?assertMatch({ok, <<"HTTP/1.0 401", _/binary>>}, listen_once("")),
        %% Let the closed listeners' logouts land before the duplicate check.
        timer:sleep(200),
        %% allow_duplicate_users=0: while alice is connected, a second
        %% connection for alice is refused; after she leaves it is allowed.
        {ok, A1} = ice_test_helpers:connect(),
        ok = gen_tcp:send(A1, ["GET /live HTTP/1.1\r\n", Alice, "\r\n\r\n"]),
        {ok, <<"HTTP/1.0 200 OK", _/binary>>} = gen_tcp:recv(A1, 0, 2000),
        ?assertMatch({ok, <<"HTTP/1.0 401", _/binary>>}, listen_once(Alice)),
        gen_tcp:close(A1),
        timer:sleep(200),
        ?assertMatch({ok, <<"HTTP/1.0 200 OK", _/binary>>}, listen_once(Alice))
    end).

htpasswd_rejects_without_auth_header_test() ->
    File = ice_test_helpers:tmpfile("htpasswd"),
    Auth = [{type, "htpasswd"}, {option, [{name, "filename"}, {value, File}]}],
    M = [{'mount-name', "/live"}, {authentication, Auth}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        ?assertMatch({ok, <<"HTTP/1.0 401", _/binary>>}, listen_once(""))
    end).

url_auth_test() ->
    Dir = ice_test_helpers:start_auth_server(#{"icecast-auth-user" => "1",
                                               "icecast-auth-timelimit" => "60"}),
    Opts = [{option, [{name, "listener_add"}, {value, Dir}]},
            {option, [{name, "listener_remove"}, {value, Dir}]},
            {option, [{name, "timelimit_header"}, {value, "icecast-auth-timelimit:"}]}],
    M = [{'mount-name', "/live"}, {authentication, [{type, "url"} | Opts]}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, Src} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, L} = ice_test_helpers:connect(),
        ok = gen_tcp:send(L, ["GET /live HTTP/1.1\r\nHost: x\r\nUser-Agent: MyPlayer\r\n\r\n"]),
        ?assertMatch({ok, <<"HTTP/1.0 200 OK", _/binary>>}, gen_tcp:recv(L, 0, 3000)),
        Post = ice_test_helpers:last_auth_post(Dir),
        ?assertMatch(#{<<"action">> := <<"listener_add">>, <<"mount">> := <<"/live">>,
                       <<"ip">> := <<"127.0.0.1">>, <<"agent">> := <<"MyPlayer">>}, Post),
        ?assertEqual(<<"radio.example.com">>, maps:get(<<"server">>, Post)),
        gen_tcp:close(L),
        gen_tcp:close(Src),
        Remove = ice_test_helpers:await_auth_post(Dir, <<"listener_remove">>),
        ?assertMatch(#{<<"duration">> := _}, Remove)
    end).

url_auth_rejects_test() ->
    Dir = ice_test_helpers:start_auth_server(#{}),
    M = [{'mount-name', "/live"}, {authentication, [{type, "url"}, {option, [{name, "listener_add"}, {value, Dir}]}]}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        ?assertMatch({ok, <<"HTTP/1.0 401", _/binary>>}, listen_once(""))
    end).

url_auth_down_test() ->
    M = [{'mount-name', "/live"}, {authentication, [{type, "url"}, {option, [{name, "listener_add"}, {value, "http://127.0.0.1:1/nope"}]}]}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, _} = ice_test_helpers:source(<<"/live">>, #{}),
        ?assertMatch({ok, <<"HTTP/1.0 401", _/binary>>}, listen_once(""))
    end).

url_auth_timelimit_test() ->
    Dir = ice_test_helpers:start_auth_server(#{"icecast-auth-user" => "1", "icecast-auth-timelimit" => "1"}),
    Opts = [{option, [{name, "listener_add"}, {value, Dir}]},
            {option, [{name, "timelimit_header"}, {value, "icecast-auth-timelimit:"}]}],
    M = [{'mount-name', "/live"}, {authentication, [{type, "url"} | Opts]}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, Src} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, L} = ice_test_helpers:connect(),
        ok = gen_tcp:send(L, "GET /live HTTP/1.1\r\n\r\n"),
        {ok, <<"HTTP/1.0 200 OK", _/binary>>} = gen_tcp:recv(L, 0, 3000),
        ?assertEqual({error, closed}, gen_tcp:recv(L, 0, 3000)),
        gen_tcp:close(Src)
    end).

url_auth_headers_test() ->
    Dir = ice_test_helpers:start_auth_server(#{"icecast-auth-user" => "1"}),
    Opts = [{option, [{name, "listener_add"}, {value, Dir}]},
            {option, [{name, "headers"}, {value, "x-pragma,x-token"}]},
            {option, [{name, "header_prefix"}, {value, "ClientHeader."}]}],
    M = [{'mount-name', "/live"}, {authentication, [{type, "url"} | Opts]}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, Src} = ice_test_helpers:source(<<"/live">>, #{}),
        {ok, L} = ice_test_helpers:connect(),
        ok = gen_tcp:send(L, ["GET /live HTTP/1.1\r\nX-Token: abc\r\nX-Other: z\r\n\r\n"]),
        {ok, <<"HTTP/1.0 200 OK", _/binary>>} = gen_tcp:recv(L, 0, 3000),
        Post = ice_test_helpers:last_auth_post(Dir),
        ?assertEqual(<<"abc">>, maps:get(<<"ClientHeader.x-token">>, Post)),
        ?assertEqual(undefined, maps:get(<<"ClientHeader.x-other">>, Post, undefined)),
        gen_tcp:close(L), gen_tcp:close(Src)
    end).

stream_auth_test() ->
    Dir = ice_test_helpers:start_auth_server(#{"icecast-auth-user" => "1"}),
    M = [{'mount-name', "/live"}, {authentication, [{type, "url"}, {option, [{name, "stream_auth"}, {value, Dir}]}]}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        Post = ice_test_helpers:await_auth_post(Dir, <<"stream_auth">>),
        ?assertMatch(#{<<"user">> := <<"source">>, <<"mount">> := <<"/live">>}, Post),
        gen_tcp:close(S)
    end).

stream_auth_rejects_test() ->
    Dir = ice_test_helpers:start_auth_server(#{}),
    M = [{'mount-name', "/live"}, {authentication, [{type, "url"}, {option, [{name, "stream_auth"}, {value, Dir}]}]}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, S} = ice_test_helpers:connect(),
        ok = gen_tcp:send(S, ["SOURCE /live ICE/1.0\r\nAuthorization: Basic ", ice_test_helpers:b64("source:pw"), "\r\n\r\n"]),
        ?assertMatch({ok, <<"HTTP/1.0 401", _/binary>>}, gen_tcp:recv(S, 0, 3000)),
        ?assertEqual(undefined, ice_mount:whereis_mount(<<"/live">>))
    end).

mount_add_remove_test() ->
    Dir = ice_test_helpers:start_auth_server(#{}),
    Opts = [{option, [{name, "mount_add"}, {value, Dir}]},
            {option, [{name, "mount_remove"}, {value, Dir}]}],
    M = [{'mount-name', "/live"}, {authentication, [{type, "url"} | Opts]}],
    ice_test_helpers:with_station([{'source-password', "pw"}, {mount, M}], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        Add = ice_test_helpers:await_auth_post(Dir, <<"mount_add">>),
        ?assertMatch(#{<<"mount">> := <<"/live">>, <<"server">> := <<"radio.example.com">>}, Add),
        gen_tcp:close(S),
        Remove = ice_test_helpers:await_auth_post(Dir, <<"mount_remove">>),
        ?assertMatch(#{<<"mount">> := <<"/live">>}, Remove)
    end).
