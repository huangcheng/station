%%% The playlists API: its own port, the admin password as a Bearer
%%% token, JSON in and out, over a real socket.
-module(ice_playlists_api_tests).

-include_lib("eunit/include/eunit.hrl").
-include("ice_playlists.hrl").

-define(TOKEN, "hackme").

%% Each test boots Mnesia and the API; real processes take longer than
%% eunit's default five seconds, and naming each here runs it once.
api_test_() ->
    [     {timeout, 20, {"unauthorized on every route", fun unauthorized_on_every_route/0}},
     {timeout, 20, {"peer removal persists until restored", fun peer_removal/0}},
     {timeout, 20, {"create conflict and get", fun create_conflict_and_get/0}},
     {timeout, 20, {"invalid name", fun invalid_name/0}},
     {timeout, 20, {"library values", fun library_values/0}},
     {timeout, 20, {"replace and delete", fun replace_and_delete/0}},
     {timeout, 20, {"bind address is honoured", fun bind_address_is_honoured/0}},
     {timeout, 20, {"empty playlist reports empty", fun empty_playlist_reports_empty/0}},
     {timeout, 20, {"tracks without a mount report stopped", fun tracks_without_a_mount_report_stopped/0}},
     {timeout, 20, {"library roots round trip", fun library_roots_round_trip/0}},
     {timeout, 20, {"problems are kept and cleared", fun problems_are_kept_and_cleared/0}},
     {timeout, 30, {"a file is deleted into the trash, listed, and restored", fun delete_trash_restore/0}},
     {timeout, 20, {"a zip member is refused with 409, an unknown ref is 404", fun delete_refusals/0}},
     {timeout, 20, {"the error log and the audit trail are served, newest first", fun logs_and_audit/0}},
     {timeout, 20, {"a track with a title outside Latin-1 is served", fun unicode_titles/0}},
     {timeout, 20, {"a bridge that does not answer does not hold the request", fun silent_bridge_does_not_stall/0}},
     {timeout, 20, {"skip asks the bridge to move on, and 404 for an unknown playlist", fun skip_asks_the_bridge/0}}].

%% No token, or a wrong one: 401 on every route, before anything else.
unauthorized_on_every_route() ->
    with_api(fun(Port) ->
        ?assertEqual({401, <<"unauthorized">>}, code(req(Port, "GET", "/playlists"))),
        ?assertEqual({401, <<"unauthorized">>}, code(req(Port, "POST", "/playlists",
                                                                        "{\"name\":\"x\",\"entries\":[]}", ""))),
        ?assertEqual({401, <<"unauthorized">>}, code(req(Port, "GET", "/library/genres", "", "Bearer wrong"))),
        ?assertEqual({401, <<"unauthorized">>}, code(req(Port, "GET", "/playlists", "", "Bearer wrong"))),
        ?assertEqual({401, <<"unauthorized">>}, code(req(Port, "GET", "/network"))),
        {200, Network} = req(Port, "GET", "/network", token()),
        ?assertEqual(atom_to_binary(node(), utf8), maps:get(<<"node">>, Network)),
        ?assert(is_integer(maps:get(<<"memory_bytes">>, Network))),
        ?assertEqual([], ice_playlists_store:list())
    end).

peer_removal() ->
    with_api(fun(Port) ->
        Name = <<"retired@localhost">>,
        Path = "/network/membership",
        Policy = #{<<"node">> => Name, <<"removed">> => true},
        Write = fun(P) -> req(Port, "PUT", Path, json:encode(P), token()) end,
        ok = ice_cluster:set_nodes([]),
        {ok, Cluster} = ice_cluster:start_link(),
        File = filename:join(ice_library:dir(), "station-removed.json"),
        try
            ok = ice_cluster:set_nodes([binary_to_list(Name)]),
            ?assertMatch({401, _}, req(Port, "PUT", Path, json:encode(Policy), "")),
            ?assertMatch({400, _}, Write(Policy#{<<"node">> => atom_to_binary(node(), utf8)})),
            ?assertMatch({400, _}, Write(Policy#{<<"node">> => <<"bad">>})),
            ?assertEqual([binary_to_list(Name)], ice_cluster:configured_nodes()),
            ?assertEqual({200, Policy}, Write(Policy)),
            {ok, Data} = file:read_file(File),
            ?assertEqual([Name], json:decode(Data)),
            persistent_term:erase(ice_peer_policy),
            ok = ice_peer_policy:load(),
            {200, Net} = req(Port, "GET", "/network", token()),
            ?assertEqual([Name], maps:get(<<"removed">>, Net)),
            ?assertNot(lists:any(fun(P) -> maps:get(<<"node">>, P) =:= Name end,
                                 maps:get(<<"peers">>, Net))),
            Restore = Policy#{<<"removed">> => false},
            ?assertEqual({200, Restore}, Write(Restore)),
            ?assertEqual([binary_to_list(Name)], ice_cluster:configured_nodes()),
            ?assertEqual(Cluster, whereis(ice_cluster))
        after
            ok = ice_cluster:set_nodes([]),
            %% Shutdown propagates to the linked registry and pg scope.
            unlink(Cluster),
            gen_server:stop(Cluster, shutdown, infinity),
            persistent_term:erase(ice_peer_policy),
            file:delete(File)
        end
    end).

create_conflict_and_get() ->
    with_api(fun(Port) ->
        Body = "{\"name\":\"genshin\",\"order\":\"sorted\",\"entries\":[{\"type\":\"genre\",\"value\":\"Soundtrack\"}]}",
        {201, Created} = req(Port, "POST", "/playlists", Body, token()),
        ?assertEqual(<<"genshin">>, maps:get(<<"name">>, Created)),
        ?assertEqual(<<"/genshin">>, maps:get(<<"mount">>, Created)),
        ?assertEqual(0, maps:get(<<"tracks">>, Created)),
        ?assertEqual(<<"empty">>, maps:get(<<"status">>, Created)),
        ?assertEqual([{<<"genre">>, <<"Soundtrack">>}],
                     [{maps:get(<<"type">>, E), maps:get(<<"value">>, E)} || E <- maps:get(<<"entries">>, Created)]),
        {409, Conflict} = req(Port, "POST", "/playlists", Body, token()),
        ?assertEqual(<<"exists">>, maps:get(<<"error">>, Conflict)),
        {200, Got} = req(Port, "GET", "/playlists/genshin", token()),
        ?assertEqual(<<"genshin">>, maps:get(<<"name">>, Got)),
        {200, List} = req(Port, "GET", "/playlists", token()),
        ?assertEqual([<<"genshin">>], [maps:get(<<"name">>, P) || P <- List]),
        {404, Missing} = req(Port, "GET", "/playlists/nope", token()),
        ?assertEqual(<<"not_found">>, maps:get(<<"error">>, Missing))
    end).

%% A name is the mount: lowercase letters, digits and dashes only.
invalid_name() ->
    with_api(fun(Port) ->
        {400, Bad} = req(Port, "POST", "/playlists",
                         "{\"name\":\"Genshin Impact\",\"entries\":[]}", token()),
        ?assertEqual(<<"invalid_name">>, maps:get(<<"error">>, Bad)),
        {400, Bad2} = req(Port, "POST", "/playlists",
                          "{\"name\":\"ok\",\"entries\":[{\"type\":\"nope\",\"value\":\"x\"}]}", token()),
        ?assertEqual(<<"invalid_entry">>, maps:get(<<"error">>, Bad2)),
        {400, Bad3} = req(Port, "POST", "/playlists", "not json", token()),
        ?assertEqual(<<"bad_json">>, maps:get(<<"error">>, Bad3)),
        ?assertEqual([], ice_playlists_store:list())
    end).

%% The picker offers the values that exist, normalised and sorted.
library_values() ->
    with_api(fun(Port) ->
        ok = ice_playlists_store:set_tracks(
               [#track{ref = "r1", artist = "HOYO-MiX", album = "A1", genre = "Soundtrack"},
                #track{ref = "r2", artist = "hoyo-mix", album = "A1", genre = "soundtrack "},
                #track{ref = "r3", artist = "Lana", album = "A2", genre = "Pop"}]),
        {200, Genres} = req(Port, "GET", "/library/genres", token()),
        ?assertEqual([<<"pop">>, <<"soundtrack">>], Genres),
        {200, Artists} = req(Port, "GET", "/library/artists", token()),
        ?assertEqual([<<"hoyo-mix">>, <<"lana">>], Artists),
        {200, Albums} = req(Port, "GET", "/library/albums", token()),
        ?assertEqual([<<"a1">>, <<"a2">>], Albums),
        {200, Found} = req(Port, "GET", "/library/tracks?q=lan", token()),
        ?assertEqual([<<"r3">>], [maps:get(<<"ref">>, T) || T <- Found])
    end).

replace_and_delete() ->
    with_api(fun(Port) ->
        {201, _} = req(Port, "POST", "/playlists",
                       "{\"name\":\"p\",\"entries\":[{\"type\":\"genre\",\"value\":\"Pop\"}]}", token()),
        {200, Replaced} = req(Port, "PUT", "/playlists/p",
                              "{\"order\":\"shuffle\",\"entries\":[{\"type\":\"artist\",\"value\":\"Lana\"}]}", token()),
        ?assertEqual(<<"shuffle">>, maps:get(<<"order">>, Replaced)),
        ?assertEqual([{<<"artist">>, <<"Lana">>}],
                     [{maps:get(<<"type">>, E), maps:get(<<"value">>, E)} || E <- maps:get(<<"entries">>, Replaced)]),
        {404, _} = req(Port, "PUT", "/playlists/nope", "{\"entries\":[]}", token()),
        ?assertEqual({204, #{}}, req(Port, "DELETE", "/playlists/p", token())),
        ?assertEqual([], ice_playlists_store:list()),
        {404, _} = req(Port, "DELETE", "/playlists/p", token())
    end).

%% A bind other than loopback makes the API reachable on that address,
%% which is how a published port or a proxy on another host gets to it.
bind_address_is_honoured() ->
    case non_loopback_address() of
        undefined -> ok;    %% a host with no other address: nothing to prove
        Addr ->
            with_api(fun(Port) ->
                {ok, S} = gen_tcp:connect(Addr, Port, [binary, {active, false}, {packet, raw}]),
                ok = gen_tcp:send(S, ["GET /playlists HTTP/1.1\r\nHost: x\r\nAuthorization: ", token(),
                                      "\r\n\r\n"]),
                {200, [First | _]} = read_response(S),
                gen_tcp:close(S),
                ?assertEqual(<<"genshin">>, maps:get(<<"name">>, First))
            end, #{bind => Addr})
    end.

%% No tracks: nothing to play, nobody listening.
empty_playlist_reports_empty() ->
    with_api(fun(Port) ->
        {201, P} = req(Port, "POST", "/playlists", "{\"name\":\"e\",\"entries\":[]}", token()),
        ?assertEqual(<<"empty">>, maps:get(<<"status">>, P)),
        ?assertEqual(null, maps:get(<<"now">>, P)),
        ?assertEqual(0, maps:get(<<"listeners">>, P))
    end).

%% Tracks but no instance running in this test: stopped, not empty,
%% and nothing playing. The two fields are present, never missing.
tracks_without_a_mount_report_stopped() ->
    with_api(fun(Port) ->
        ok = ice_playlists_store:set_tracks([#track{ref = "r1", title = "T1", artist = "A", genre = "G"}]),
        {201, _} = req(Port, "POST", "/playlists",
                       "{\"name\":\"g\",\"entries\":[{\"type\":\"genre\",\"value\":\"G\"}]}", token()),
        {200, P} = req(Port, "GET", "/playlists/g", "", token()),
        ?assertEqual(<<"stopped">>, maps:get(<<"status">>, P)),
        ?assertEqual(null, maps:get(<<"now">>, P)),
        ?assertEqual(0, maps:get(<<"listeners">>, P))
    end).

%% The roots are read and replaced through the API, and a root that is
%% not a directory is refused without changing the ones in force.
library_roots_round_trip() ->
    with_api(fun(Port) ->
        Dir = filename:join(os:getenv("TMPDIR", "/tmp"), "console-roots-" ++ os:getpid() ++ "-" ++ integer_to_list(erlang:unique_integer([positive, monotonic]))),
        ok = file:make_dir(Dir),
        try
            {200, R0} = req(Port, "GET", "/library/roots", "", token()),
            ?assertEqual([], maps:get(<<"roots">>, R0)),
            {200, R1} = req(Port, "PUT", "/library/roots", "{\"roots\":[\"" ++ Dir ++ "\"]}", token()),
            ?assertEqual([list_to_binary(Dir)], maps:get(<<"roots">>, R1)),
            {400, Bad} = req(Port, "PUT", "/library/roots", "{\"roots\":[\"/no/such/dir\"]}", token()),
            ?assertEqual(<<"invalid_root">>, maps:get(<<"error">>, Bad)),
            {200, R2} = req(Port, "GET", "/library/roots", "", token()),
            ?assertEqual([list_to_binary(Dir)], maps:get(<<"roots">>, R2))
        after file:del_dir(Dir)
        end
    end).

%% A problem is kept per file, newest first, and cleared when the file
%% later plays.
problems_are_kept_and_cleared() ->
    with_api(fun(Port) ->
        ice_playlists_store ! {problem, "/lib/broken.flac", {ffmpeg_exit, 1}},
        ice_playlists_store ! {problem, "/lib/other.flac", {decoder_failed, eof}},
        ok = ice_test_helpers:await(fun() -> length(ice_playlists_store:problems()) end, 2, 100),
        {200, List} = req(Port, "GET", "/library/problems", "", token()),
        ?assertEqual([<<"/lib/other.flac">>, <<"/lib/broken.flac">>], [maps:get(<<"ref">>, P) || P <- List]),
        ?assertEqual(<<"decoder_failed,eof">>, maps:get(<<"reason">>, hd(List))),
        ?assert(is_integer(maps:get(<<"at">>, hd(List)))),
        ice_playlists_store ! {problem, "/lib/broken.flac", solved},
        ok = ice_test_helpers:await(fun() -> [R || #{ref := R} <- ice_playlists_store:problems()] end, ["/lib/other.flac"], 100),
        {200, List2} = req(Port, "GET", "/library/problems", "", token()),
        ?assertEqual([<<"/lib/other.flac">>], [maps:get(<<"ref">>, P) || P <- List2])
    end).

%% The console's path: DELETE moves the file to the trash and answers
%% with its id; GET /trash lists it; restore puts it back.
delete_trash_restore() ->
    with_api(fun(Port) ->
        Dir = filename:join(os:getenv("TMPDIR", "/tmp"), "console-del-" ++ os:getpid() ++ "-" ++ integer_to_list(erlang:unique_integer([positive, monotonic]))),
        ok = file:make_dir(Dir),
        try
            Src = filename:join(Dir, "a.flac"),
            ok = file:write_file(Src, <<"audio">>),
            ok = ice_playlists_store:set_tracks([#track{ref = Src, title = "A", kind = file}]),
            %% the ref is URL-encoded in the path
            Enc = uri_string:quote(Src),
            {200, D} = req(Port, "DELETE", "/library/tracks/" ++ Enc, "", token()),
            Id = maps:get(<<"id">>, D),
            ?assertNot(filelib:is_regular(Src)),
            {200, [Row]} = req(Port, "GET", "/trash", "", token()),
            ?assertEqual(Id, maps:get(<<"id">>, Row)),
            {204, _} = req(Port, "POST", "/trash/" ++ binary_to_list(Id) ++ "/restore", "", token()),
            ?assert(filelib:is_regular(Src)),
            {200, []} = req(Port, "GET", "/trash", "", token()),
            %% the audit file has the delete and the restore, in that order
            {ok, Bin} = file:read_file(filename:join(ice_library:dir(), "audit.log")),
            Actions = [maps:get(<<"action">>, json:decode(L)) || L <- binary:split(Bin, <<"\n">>, [global, trim_all])],
            ?assertEqual([<<"delete">>, <<"restore">>], Actions)
        after
            catch rm_rf(Dir)
        end
    end).

%% A zip member cannot go alone; an unknown ref is not there.
delete_refusals() ->
    with_api(fun(Port) ->
        Ref = "zip:/nowhere/album.zip!x/01.flac",
        ok = ice_playlists_store:set_tracks([#track{ref = Ref, title = "Z", kind = zip_member}]),
        {409, C} = req(Port, "DELETE", "/library/tracks/" ++ uri_string:quote(Ref), "", token()),
        ?assertEqual(<<"zip_member">>, maps:get(<<"error">>, C)),
        {404, N} = req(Port, "DELETE", "/library/tracks/" ++ uri_string:quote("/no/such.flac"), "", token()),
        ?assertEqual(<<"not_found">>, maps:get(<<"error">>, N))
    end).

rm_rf(Path) ->
    case filelib:is_dir(Path) of
        true -> [catch rm_rf(filename:join(Path, N)) || N <- filelib:wildcard("*", Path)], catch file:del_dir(Path);
        false -> catch file:delete(Path)
    end.

%% GET /logs tails the error log: newest first, filtered, bounded. The
%% path comes from the station's config. GET /audit serves the audit
%% file the same way, decoded. An absent file is an empty list.
logs_and_audit() ->
    with_api(fun(Port) ->
        Dir = filename:join(os:getenv("TMPDIR", "/tmp"), "console-log-" ++ os:getpid() ++ "-" ++ integer_to_list(erlang:unique_integer([positive, monotonic]))),
        ok = file:make_dir(Dir),
        try
            %% a log where the station keeps it: <logdir>/<errorlog>
            {ok, _} = ice_config:load(ice_test_helpers:write_config([{listen_socket, [{port, 0}]}])),
            #{logdir := LogDir} = ice_config:get(paths),
            ok = filelib:ensure_dir(filename:join(LogDir, "x")),
            ok = file:write_file(filename:join(LogDir, "error.log"),
                                 <<"[2026-12-24  10:00:00] INFO old\n"
                                   "[2026-12-24  10:00:01] WARN newer\n">>),
            {200, Rows} = req(Port, "GET", "/logs?limit=10", "", token()),
            ?assertEqual([<<"[2026-12-24  10:00:01] WARN newer">>, <<"[2026-12-24  10:00:00] INFO old">>],
                         [maps:get(<<"text">>, R) || R <- Rows]),
            {200, Warn} = req(Port, "GET", "/logs?level=WARN&limit=10", "", token()),
            ?assertEqual(1, length(Warn)),
            %% an action was audited earlier in this test run; the route serves it
            ice_maintenance:audit(probe, "/x"),
            {200, Audit} = req(Port, "GET", "/audit?limit=5", "", token()),
            ?assertEqual(<<"probe">>, maps:get(<<"action">>, hd(Audit))),
            %% a log that does not exist is empty, not an error
            file:delete(filename:join(LogDir, "error.log")),
            {200, []} = req(Port, "GET", "/logs", "", token())
        after
            catch rm_rf(Dir)
        end
    end).

%% A bridge that is up but silent (busy, or stuck) must not turn a
%% playlist listing into a second per playlist: the console polls it.
%% The answer is a local message round trip, so the wait is short.
silent_bridge_does_not_stall() ->
    with_api(fun(Port) ->
        {201, _} = req(Port, "POST", "/playlists", "{\"name\":\"s\",\"entries\":[]}", token()),
        %% registered, and never answers
        Bridge = spawn(fun() -> receive stop -> ok end end),
        register(playout_instances, Bridge),
        try
            T0 = erlang:monotonic_time(millisecond),
            {200, P} = req(Port, "GET", "/playlists/s", "", token()),
            Elapsed = erlang:monotonic_time(millisecond) - T0,
            ?assertEqual(null, maps:get(<<"now">>, P)),
            ?assert(Elapsed < 500, {"the request took", Elapsed, "ms"})
        after
            Bridge ! stop,
            unregister(playout_instances)
        end
    end).

%% Skip: the console's action. The station asks playout's bridge, by
%% message, to stop the playlist's current track; the bridge answers ok.
skip_asks_the_bridge() ->
    with_api(fun(Port) ->
        {201, _} = req(Port, "POST", "/playlists", "{\"name\":\"s\",\"entries\":[]}", token()),
        Self = self(),
        %% A stand-in for the bridge. It answers {now, ...} with a playing
        %% track, and reports the ref the skip named, so the test can assert
        %% the ref is a real track ref and not undefined: a 204 proved only
        %% that the route returned, which is how a skip that did nothing
        %% passed every test.
        Bridge = spawn(fun() -> bridge_loop(Self) end),
        register(playout_instances, Bridge),
        try
            {204, _} = req(Port, "POST", "/playlists/s/skip", "", token()),
            {skip_ref, Ref} = (receive M = {skip_ref, _} -> M after 1000 -> {skip_ref, timeout} end),
            %% The ref the API sends must be the track the bridge just
            %% reported, in the same representation: a 204 proved only that
            %% the route returned, which is how a skip that did nothing
            %% passed every test. JSON's binary is the identity here, not
            %% binary_to_list/1 of it, which would be a list of bytes.
            ?assertEqual(unicode:characters_to_binary("/lib/雪.flac"), Ref),
            {404, _} = req(Port, "POST", "/playlists/nope/skip", "", token())
        after
            Bridge ! stop, unregister(playout_instances)
        end
    end).

bridge_loop(Test) ->
    receive
        {now, From, _Name, R} ->
            From ! {now, R, #{ref => "/lib/雪.flac", title => "雪"}},
            bridge_loop(Test);
        {skip_track, From, Ref, R0} ->
            From ! {skip_track, R0, ok},
            Test ! {skip_ref, Ref},
            bridge_loop(Test);
        stop -> ok
    end.

%% The library is not only English: a title or an artist in Chinese,
%% or any script, is served as JSON. list_to_binary takes bytes 0-255 and
%% raised on a codepoint list; the real library's titles found it.
unicode_titles() ->
    with_api(fun(Port) ->
        Title = unicode:characters_to_list("至冬 Snezhnaya"),
        Artist = unicode:characters_to_list("HOYO-MiX"),
        Ref = unicode:characters_to_list("/lib/被雪覆盖的轨道交通对话框.flac"),
        ok = ice_playlists_store:set_tracks([#track{ref = Ref, title = Title, artist = Artist, genre = "OST"}]),
        {200, [T]} = req(Port, "GET", "/library/tracks", "", token()),
        ?assertEqual(<<"至冬 Snezhnaya"/utf8>>, maps:get(<<"title">>, T)),
        ?assertEqual(<<"HOYO-MiX"/utf8>>, maps:get(<<"artist">>, T)),
        ?assertEqual(<<"/lib/被雪覆盖的轨道交通对话框.flac"/utf8>>, maps:get(<<"ref">>, T)),
        {200, Artists} = req(Port, "GET", "/library/artists", "", token()),
        ?assert(lists:member(<<"hoyo-mix">>, Artists))
    end).

%% ---- helpers ----

token() -> "Bearer " ++ ?TOKEN.

with_api(Fun) ->
    with_api(Fun, #{}).

%% Extra overrides the <playlists> config; tests of <bind> use it.
with_api(Fun, Extra) ->
    application:load(ice_ext),
    {ok, _} = ice_config:load(ice_test_helpers:write_config([])),
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"), "playlists-api-" ++ os:getpid() ++ "-" ++
                        integer_to_list(erlang:unique_integer([positive, monotonic]))),
    ok = ice_playlists_schema:migrate(Dir),
    ok = ice_playlists_store:clear(),
    Config = maps:merge(#{port => 0, dir => Dir, roots => [], bind => {127, 0, 0, 1}}, Extra),
    ok = ice_library:set_config(Config),
    case maps:is_key(bind, Extra) of
        true -> {ok, _} = ice_playlists_store:create("genshin", sorted, [{genre, "Soundtrack"}]);
        false -> ok
    end,
    {ok, _} = ice_playlists_store:start_link(),
    {ok, _} = ice_playlists_api:start_link(),
    Port = ice_playlists_api:port(),
    try Fun(Port)
    after
        gen_server:stop(ice_playlists_api),
        gen_server:stop(ice_playlists_store),
        mnesia:stop(),
        no = wait_stopped(100),
        mnesia:delete_schema([node()]),
        %% delete_schema removes Mnesia's files, not the directory
        file:del_dir(Dir)
    end.

%% An address of this host other than loopback, if there is one.
non_loopback_address() ->
    {ok, Ifs} = inet:getif(),
    %% The first address listed may be one a proxy or VPN tool adds
    %% (198.18.0.0/15, the benchmarking range): it binds and connects,
    %% but the traffic is swallowed and the response never arrives. Take
    %% the first address that is real: not loopback, not that range.
    Candidates = [Addr || {Addr, _Broad, _Mask} <- Ifs,
                            not lists:member(Addr, [{127, 0, 0, 1}, {0, 0, 0, 0}]),
                            not proxy_range(Addr)],
    case Candidates of
        [Addr | _] -> Addr;
        [] -> undefined
    end.

proxy_range({198, B, _, _}) when B >= 18, B =< 19 -> true;
proxy_range(_) -> false.

wait_stopped(0) -> timeout;
wait_stopped(N) ->
    case mnesia:system_info(is_running) of
        no -> no;
        _ -> timer:sleep(20), wait_stopped(N - 1)
    end.

%% The status and the error code, for the routes where only those matter.
code({Status, #{<<"error">> := E}}) -> {Status, E}.

req(Port, Method, Path) -> req(Port, Method, Path, "", "").
req(Port, Method, Path, Auth) -> req(Port, Method, Path, "", Auth).

req(Port, Method, Path, Body, Auth) ->
    {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {packet, raw}, {active, false}]),
    Headers = case Auth of
        "" -> [];
        _ -> [{"Authorization", Auth}]
    end ++ [{"Content-Type", "application/json"}],
    Head = [[Method, " ", Path, " HTTP/1.1\r\nHost: x\r\n"],
            [[K, ": ", V, "\r\n"] || {K, V} <- Headers],
            "Content-Length: ", integer_to_list(iolist_size(Body)), "\r\n\r\n"],
    ok = gen_tcp:send(S, [Head, Body]),
    {Status, Json} = read_response(S),
    gen_tcp:close(S),
    {Status, Json}.

read_response(S) ->
    %% Generous: in a full run another module may be booting a peer node,
    %% and a tight five seconds saw a timeout instead of the answer.
    {ok, Head} = gen_tcp:recv(S, 0, 15000),
    %% recv may deliver head and body together: the head ends at CRLFCRLF.
    {HeadPart, BodyStart} = case binary:split(Head, <<"\r\n\r\n">>) of
        [H, B] -> {H, B};
        [H] -> {H, <<>>}
    end,
    [StatusLine | HeaderLines] = binary:split(HeadPart, <<"\r\n">>, [global]),
    [_, Code | _] = binary:split(StatusLine, <<" ">>, [global]),
    Headers = [string:lowercase(H) || H <- HeaderLines],
    Len = case [L || <<"content-length:", L/binary>> <- Headers] of
        [L] -> binary_to_integer(string:trim(L));
        [] -> 0
    end,
    Body = case Len - byte_size(BodyStart) of
        N when N =< 0 -> BodyStart;
        N ->
            {ok, More} = gen_tcp:recv(S, N, 5000),
            <<BodyStart/binary, More/binary>>
    end,
    Json = case Body of
        <<>> -> #{};
        _ -> json:decode(Body)
    end,
    {binary_to_integer(Code), Json}.

%% The compose page's preview: the selectors a draft names, resolved to a
%% count and a sample, without saving anything.
preview_resolves_a_draft_without_saving_test() ->
    with_api(fun(Port) ->
        Dir = "/srv/music/album",
        %% the library is seeded straight into the store: no scanner runs in
        %% this harness
        ok = ice_playlists_store:set_tracks(
               [#track{ref = Dir ++ "/one.flac", title = "One", artist = "A"},
                #track{ref = Dir ++ "/two.flac", title = "Two", artist = "A"}]),
        Body = "{\"order\":\"sorted\",\"entries\":[{\"type\":\"folder\",\"value\":\"" ++ Dir ++ "\"}]}",
        {200, P} = req(Port, "POST", "/playlists/preview", Body, token()),
        ?assertEqual(2, maps:get(<<"tracks">>, P)),
        Sample = maps:get(<<"sample">>, P),
        ?assertEqual(2, length(Sample)),
        [?assert(maps:is_key(<<"title">>, T)) || T <- Sample],
        %% nothing was saved: no playlist of any name was created by a preview
        ?assertEqual({404, not_found}, case ice_playlists_store:get("preview") of {ok, _} -> {200, created}; {error, not_found} -> {404, not_found} end)
    end).

preview_empty_selectors_test() ->
    with_api(fun(Port) ->
        {200, P} = req(Port, "POST", "/playlists/preview", "{\"order\":\"sorted\",\"entries\":[]}", token()),
        ?assertEqual(0, maps:get(<<"tracks">>, P)),
        ?assertEqual([], maps:get(<<"sample">>, P))
    end).

preview_malformed_selector_test() ->
    with_api(fun(Port) ->
        {Code, _} = req(Port, "POST", "/playlists/preview", "{\"order\":\"sorted\",\"entries\":[{\"type\":\"nonsense\",\"value\":\"x\"}]}", token()),
        ?assertEqual(400, Code)
    end).
