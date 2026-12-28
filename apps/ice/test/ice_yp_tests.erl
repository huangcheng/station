%%% YP directory listing, aligned to Icecast 2.4.4 yp.c: POST action=add
%%% (sn, genre, cpswd, desc, url, listenurl, type, stype, b, audio_info),
%%% a SID: response header, touch every touch_interval (first after 5 s),
%%% remove with sid.
-module(ice_yp_tests).

-include_lib("eunit/include/eunit.hrl").

-export([start_directory/1]).

%% The first YP touch is 5 s after add, by protocol; allow for it.
yp_test_() ->
    [{timeout, 40, {"add, touch and remove", fun add_touch_remove/0}},
     {timeout, 20, {"no-yp keeps a public mount off the directory", fun no_yp_keeps_a_mount_off/0}},
     {timeout, 20, {"no-yp of 1 lets a public mount list", fun no_yp_one_lists/0}}].

-define(TOUCH, "1").

%% A directory stub: records each POST (decoded) and answers 200 with Sid.
start_directory(Headers) ->
    {ok, Listen} = gen_tcp:listen(0, [binary, {packet, raw}, {active, false}, {reuseaddr, true}]),
    {ok, Port} = inet:port(Listen),
    Parent = self(),
    spawn(fun() -> dir_accept(Listen, Headers, Parent) end),
    "http://127.0.0.1:" ++ integer_to_list(Port) ++ "/yp".

dir_accept(Listen, Headers, Parent) ->
    case gen_tcp:accept(Listen) of
        {ok, S} ->
            Pid = spawn(fun() -> dir_conn(S, Headers, Parent) end),
            gen_tcp:controlling_process(S, Pid),
            dir_accept(Listen, Headers, Parent);
        {error, _} -> ok
    end.

dir_conn(S, Headers, Parent) ->
    case read_req(S, <<>>) of
        {ok, Body} ->
            Post = maps:from_list(parse_qs(Body)),
            Parent ! {dir_post, Post},
            ok = gen_tcp:send(S, ["HTTP/1.0 200 OK\r\n", [[H, "\r\n"] || H <- Headers], "\r\n"]),
            gen_tcp:close(S);
        _ -> ok
    end.

%% Read until the whole request (head + Content-Length body) is in.
read_req(S, Acc) ->
    case gen_tcp:recv(S, 0, 3000) of
        {ok, Data} ->
            Buf = <<Acc/binary, Data/binary>>,
            case binary:split(Buf, <<"\r\n\r\n">>) of
                [Head, Body] ->
                    Want = content_length(Head),
                    case byte_size(Body) >= Want of
                        true -> {ok, Body};
                        false -> read_req(S, Buf)
                    end;
                _ ->
                    read_req(S, Buf)
            end;
        _ ->
            {error, closed}
    end.

content_length(Head) ->
    case binary:match(string:lowercase(Head), <<"content-length:">>) of
        {Pos, _} ->
            Rest = binary:part(Head, Pos + 15, byte_size(Head) - Pos - 15),
            [Num | _] = binary:split(Rest, [<<"\r">>, <<"\n">>], [global]),
            case string:to_integer(string:trim(binary_to_list(Num))) of
                {N, _} -> N;
                _ -> 0
            end;
        nomatch ->
            0
    end.

%% application/x-www-form-urlencoded to [{K, V}], percent-decoded.
parse_qs(Bin) ->
    [{urldecode(K), urldecode(V)}
     || P <- binary:split(Bin, <<"&">>, [global]), P =/= <<>>,
        {K, V} <- [case binary:split(P, <<"=">>) of
                       [A, B] -> {A, B};
                       [A] -> {A, <<>>}
                   end]].

urldecode(B) ->
    uri_string:percent_decode(B).

%% Posts the directory received, decoded, in order.
posts() ->
    receive
        {dir_post, P} -> [P | posts()]
    after 0 -> []
    end.

await_post(Action, Tries) ->
    receive
        {dir_post, #{<<"action">> := Action} = P} -> P
    after 100 ->
        case Tries of
            0 -> error({no_post, Action});
            _ -> await_post(Action, Tries - 1)
        end
    end.

add_touch_remove() ->
    Dir = start_directory(["Sid: 7"]),
    Mount = [{'mount-name', "/live"}, {public, "1"}, {'stream-name', "Show"}],
    ice_test_helpers:with_station([{directory, [{yp_url, Dir}, {'yp-touch-interval', "1"}]},
                                   {'source-password', "pw"}, {mount, Mount}], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        Add = await_post(<<"add">>, 100),
        ?assertEqual(<<"7">>, ice_yp:sid(Dir, <<"/live">>)),
        ?assertEqual(<<"Show">>, maps:get(<<"sn">>, Add)),
        ?assertNotEqual(nomatch, binary:match(maps:get(<<"listenurl">>, Add), <<"/live">>)),
        ?assertEqual(<<"audio/mpeg">>, maps:get(<<"type">>, Add)),
        ?assertEqual(<<"1">>, maps:get(<<"public">>, Add)),
        {ok, _L} = ice_test_helpers:listen(<<"/live">>),
        ok = ice_mount:set_title(<<"/live">>, <<"Song">>),
        Touch = await_post(<<"touch">>, 150),
        ?assertEqual(<<"7">>, maps:get(<<"sid">>, Touch)),
        ?assertEqual(<<"Song">>, maps:get(<<"st">>, Touch)),
        ?assertEqual(<<"1">>, maps:get(<<"listeners">>, Touch)),
        ok = ice_mount:detach(<<"/live">>),
        Remove = await_post(<<"remove">>, 100),
        ?assertEqual(<<"7">>, maps:get(<<"sid">>, Remove))
    end).

%% Icecast's rule (cfgfile.c:730): <no-yp>0</no-yp> sets the sentinel
%% that means never list; any other value clears it. So a public mount
%% with no-yp 0 is not listed, whatever <public> says.
no_yp_keeps_a_mount_off() ->
    Dir = start_directory(["Sid: 1"]),
    Mount = [{'mount-name', "/quiet"}, {public, "1"}, {'no-yp', "0"}],
    ice_test_helpers:with_station([{directory, [{yp_url, Dir}]}, {'source-password', "pw"}, {mount, Mount}], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/quiet">>, #{<<"ice-public">> => <<"1">>}),
        %% no add post reaches the directory; a touch of an earlier mount
        %% is not this mount's listing
        receive
            {dir_post, #{<<"action">> := <<"add">>, <<"mount">> := <<"/quiet">>}} = P ->
                error({listed, P})
        after 800 -> ok
        end,
        gen_tcp:close(S)
    end).

no_yp_one_lists() ->
    Dir = start_directory(["Sid: 1"]),
    Mount = [{'mount-name', "/loud"}, {public, "1"}, {'no-yp', "1"}],
    ice_test_helpers:with_station([{directory, [{yp_url, Dir}]}, {'source-password', "pw"}, {mount, Mount}], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/loud">>, #{}),
        Add = await_post(<<"add">>, 100),
        ?assertEqual(<<"/loud">>, maps:get(<<"mount">>, Add)),
        gen_tcp:close(S)
    end).

private_not_listed_test() ->
    Dir = start_directory(["Sid: 1"]),
    Mount = [{'mount-name', "/live"}, {public, "0"}],
    ice_test_helpers:with_station([{directory, [{yp_url, Dir}]}, {'source-password', "pw"}, {mount, Mount}], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        %% not listed means no add for this mount; a remove from an
        %% earlier test's teardown is not its listing
        receive
            {dir_post, #{<<"action">> := <<"add">>, <<"mount">> := <<"/live">>}} = P ->
                error({listed, P})
        after 800 -> ok
        end,
        gen_tcp:close(S)
    end).

source_public_header_test() ->
    Dir = start_directory(["Sid: 2"]),
    ice_test_helpers:with_station([{directory, [{yp_url, Dir}]}, {'source-password', "pw"}], fun() ->
        %% ice-public: 1 from the source client enables listing.
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{<<"public">> => <<"1">>, <<"name">> => <<"N">>}),
        Add = await_post(<<"add">>, 100),
        ?assertEqual(<<"N">>, maps:get(<<"sn">>, Add)),
        gen_tcp:close(S)
    end).

directory_error_test() ->
    Dir = start_directory([]),   %% no Sid header: the add fails
    Mount = [{'mount-name', "/live"}, {public, "1"}],
    ice_test_helpers:with_station([{directory, [{yp_url, Dir}]}, {'source-password', "pw"}, {mount, Mount}], fun() ->
        %% A previous test's teardown may have posted a remove into this
        %% mailbox after its own check; only this test's posts count.
        _ = posts(),
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        timer:sleep(1500),
        %% One add attempt, no touches.
        ?assertMatch([#{<<"action">> := <<"add">>}], posts()),
        gen_tcp:close(S)
    end).

unreachable_directory_test() ->
    Mount = [{'mount-name', "/live"}, {public, "1"}],
    ice_test_helpers:with_station([{directory, [{yp_url, "http://127.0.0.1:1/yp"}]}, {'source-password', "pw"},
                                   {mount, Mount}], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/live">>, #{}),
        ?assertNotEqual(undefined, ice_mount:whereis_mount(<<"/live">>)),
        gen_tcp:close(S)
    end).

%% <public>0</public> still forces a mount off the directory, even when
%% the source says it is public: <no-yp> is an additional rule, not a
%% replacement for <public>.
public_zero_beats_the_source_test() ->
    Dir = start_directory(["Sid: 1"]),
    Mount = [{'mount-name', "/shy"}, {public, "0"}],
    ice_test_helpers:with_station([{directory, [{yp_url, Dir}]}, {'source-password', "pw"}, {mount, Mount}], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/shy">>, #{<<"public">> => <<"1">>}),
        receive
            {dir_post, #{<<"action">> := <<"add">>, <<"mount">> := <<"/shy">>}} = P -> error({listed, P})
        after 800 -> ok
        end,
        gen_tcp:close(S)
    end).
