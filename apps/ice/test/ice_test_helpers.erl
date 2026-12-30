%%% Test harness: boots the station on an ephemeral port with a temp logdir.
%%% Not a test module. Later tasks add connection helpers here as needed.
-module(ice_test_helpers).

-export([with_station/2, with_station_on/3, restart_station/1, free_port/0, port/0, logdir/0, tmpdir/0, tmpfile/1, config_path/0, write_config/1,
         render/1, basic/2, await/3]).
-export([ensure_distribution/0, notify_probe/1]).
-export([connect/0, recv_all/2, b64/1, source/2, listen/1, shoutcast_source/1, request/2, request_full/2,
         start_auth_server/1, last_auth_post/1, await_auth_post/2, stop_auth_server/1, get_body/1,
         self_signed_cert/0, port/1, send_audio/2]).
%% The peer node: a second station started with peer:start/1 by the cluster tests.
-export([write_peer_config/0, code_path/0, start_app_on/1, peer_node/0, peer_port/0, peer_connect/0,
         peer_source/2, peer_listen/1, peer_listen_head/1, peer_listen_head/2, peer_request/2, peer_request_full/2,
         send_peer_audio/2, with_peer_config/2, spawn_source/2, send_to_source/2, reconnect/1, stop_peer_sources/0,
         start_late_peer/0, stop_late_peer/1, listen_on_node/2, write_peer_config/1]).

-define(STATION, ice_test_station).

-define(BASE_CONFIG,
    "<icecast>"
    "<hostname>radio.example.com</hostname>"
    "<location>Earth</location>"
    "<admin>icemaster@radio.example.com</admin>"
    "<limits><clients>100</clients><sources>10</sources><queue-size>102400</queue-size>"
    "<header-timeout>5</header-timeout><source-timeout>10</source-timeout>"
    "<burst-size>65536</burst-size></limits>"
    "<authentication><source-password>hackme</source-password>"
    "<relay-password>hackme</relay-password><admin-user>admin</admin-user>"
    "<admin-password>hackme</admin-password></authentication>"
    "<listen-socket><port>0</port><bind-address>127.0.0.1</bind-address></listen-socket>"
    "<paths><logdir>__LOGDIR__</logdir><webroot>__WEBROOT__</webroot>"
    "<adminroot>__ADMINROOT__</adminroot></paths>"
    "<logging><accesslog>access.log</accesslog><errorlog>error.log</errorlog>"
    "<loglevel>4</loglevel></logging>"
    "__OVERRIDES__"
    "</icecast>").

%% Run Fun with the station up. Each override is {Tag, Value}: Value is a
%% string (text content) or a list of child {Tag, Value} pairs for a block.
-spec with_station([{atom() | string(), string() | [{atom() | string(), string()}]}],
                   fun(() -> term())) -> term().
with_station(Overrides, Fun) ->
    process_flag(trap_exit, true),
    Root = tmp_root(),
    ok = filelib:ensure_dir(filename:join(Root, "x")),
    LogDir = filename:join(Root, "log"),
    Web = filename:join(Root, "web"),
    Admin = filename:join(Root, "admin"),
    lists:foreach(fun(D) -> ok = filelib:ensure_dir(filename:join(D, "x")) end, [LogDir, Web, Admin]),
    [ok = file:write_file(filename:join(Web, N), C)
     || {T, Files} <- Overrides, tag(T) =:= "web_files", {N, C} <- Files],
    Path = filename:join(Root, "icecast.xml"),
    Xml = iolist_to_binary(render(Overrides, LogDir, Web, Admin)),
    ok = file:write_file(Path, Xml),
    %% The app parses this in another process; a truncated document is a
    %% harness bug, so catch it here with the path in the error.
    case file:read_file(Path) of
        {ok, Xml} -> ok;
        {ok, Other} -> error({config_readback_differs, Path, byte_size(Xml), byte_size(Other)});
        E -> error({config_readback, Path, E})
    end,
    Old = os:getenv("ICE_CONFIG"),
    true = os:putenv("ICE_CONFIG", Path),
    put(?STATION, #{root => Root, logdir => LogDir, webroot => Web}),
    try
        %% A test killed by an eunit timeout never reaches its after-block,
        %% so a station may still be running with the previous test's
        %% config. Stop it here, or ensure_all_started would be a no-op and
        %% this test would silently run against the wrong config.
        case lists:keyfind(ice_ext, 1, application:which_applications()) of
            {ice_ext, _, _} -> application:stop(ice_ext);
            false -> ok
        end,
        case lists:keyfind(ice, 1, application:which_applications()) of
            {ice, _, _} -> application:stop(ice);
            false -> ok
        end,
        application:load(ice),
        {ok, _} = application:ensure_all_started(ice),
        %% Extensions are optional for the core; the cluster tests need
        %% them, and a core test is unaffected by their presence.
        {ok, _} = application:ensure_all_started(ice_ext),
        Fun()
    after
        application:stop(ice_ext),
        application:unload(ice_ext),
        application:stop(ice),
        application:unload(ice),
        stop_peer_sources(),
        case Old of
            false -> os:unsetenv("ICE_CONFIG");
            _ -> os:putenv("ICE_CONFIG", Old)
        end,
        erase(?STATION),
        file:del_dir_r(Root)
    end.


-spec port() -> inet:port_number().
port() ->
    ice_listener:port().

-spec logdir() -> file:filename().
logdir() ->
    maps:get(logdir, get(?STATION)).

-spec tmpdir() -> file:filename().
tmpdir() ->
    maps:get(root, get(?STATION)).

%% A fresh path under TMPDIR for a file a test writes before the station
%% starts (e.g. an allow/deny list).
-spec tmpfile(string()) -> file:filename().
tmpfile(Name) ->
    %% Unique across VMs as well as within one: unique_integer/1 restarts its
    %% sequence in each VM, so a dump file from the previous run was reopened
    %% in append mode and the test read the old run's bytes.
    filename:join(os:getenv("TMPDIR", "/tmp"),
                  "ice-" ++ Name ++ "-" ++ os:getpid() ++ "-"
                  ++ integer_to_list(erlang:unique_integer([positive, monotonic]))).

-spec config_path() -> file:filename().
config_path() ->
    filename:join(tmpdir(), "icecast.xml").

%% Write a config outside a running station (for ice_config tests).
-spec write_config([{atom() | string(), string() | [{atom() | string(), string()}]}]) ->
    file:filename().
write_config(Overrides) ->
    Root = tmp_root(),
    ok = filelib:ensure_dir(filename:join(Root, "x")),
    Path = filename:join(Root, "icecast.xml"),
    ok = file:write_file(Path, render(Overrides, Root, Root, Root)),
    Path.

-spec render([{atom() | string(), string() | [{atom() | string(), string()}]}]) -> string().
render(Overrides) ->
    render(Overrides, "./log", "./web", "./admin").

%% Children of these blocks may be given at the top level; they are nested.
-define(BLOCKS,
    [{"logging", ["loglevel", "logsize", "logarchive", "accesslog", "errorlog", "playlistlog"]},
     {"authentication", ["source-password", "relay-password", "relay-user", "admin-user", "admin-password"]},
     {"limits", ["clients", "sources", "queue-size", "client-timeout", "header-timeout",
                 "source-timeout", "burst-on-connect", "burst-size"]},
     {"paths", ["basedir", "logdir", "pidfile", "webroot", "adminroot", "allow-ip", "deny-ip",
                "tls-certificate", "tls-allowed-ciphers", "ssl-certificate", "ssl-allowed-ciphers", "alias"]}]).

render(Overrides, LogDir, Web, Admin) ->
    %% Only scalar top-level overrides are nested into their block; a block
    %% override like {mount, [...]} carries its own children untouched.
    {WebFiles, Overrides1} = lists:partition(fun({T, _}) -> tag(T) =:= "web_files" end, Overrides),
    _ = WebFiles,
    {Blocks, Top} = lists:partition(fun({T, V}) -> not (is_block(V) andalso tag(T) =:= "mount") end, Overrides1),
    {Nested, Rest0} = nest(Blocks),
    Rest = Rest0 ++ Top,
    Xml = lists:flatten([element_xml(O) || O <- Rest]),
    Vars = [{"__LOGDIR__", LogDir}, {"__WEBROOT__", Web}, {"__ADMINROOT__", Admin},
            {"__OVERRIDES__", Xml}],
    Base0 = lists:foldl(fun({K, V}, Acc) -> replace(Acc, K, V) end, ?BASE_CONFIG, Vars),
    %% A test that supplies its own <listen-socket> replaces the base one.
    Base = case lists:any(fun({T, _}) -> tag(T) =:= "listen_socket" end, Rest) of
        true -> replace(Base0, "<listen-socket><port>0</port><bind-address>127.0.0.1</bind-address></listen-socket>", "");
        false -> Base0
    end,
    %% Overrides for a block's children are appended inside that block, so
    %% they replace only the keys they name (xmerl's fold takes the last).
    lists:foldl(fun({B, Kids}, Acc) ->
                        Inside = ["</", B, ">"],
                        replace(Acc, Inside, [children_xml(Kids), Inside])
                end, Base, maps:to_list(Nested)).

replace(S, K, V) ->
    binary_to_list(binary:replace(list_to_binary(S), list_to_binary(K), list_to_binary(V),
                                  [global])).

tag(T) when is_atom(T) -> atom_to_list(T);
tag(T) when is_list(T) -> T.

%% A block override carries child pairs; a scalar override is a string/int.
is_block([{_, _} | _]) -> true;
is_block(_) -> false.

%% Move top-level children into their parent block. Returns {BlocksXml, Rest}.
nest(Overrides) ->
    Belongs = fun(T) -> [B || {B, Kids} <- ?BLOCKS, lists:member(tag(T), Kids)] end,
    {Nested, Rest} = lists:foldl(
        fun(O = {T, _}, {N, R}) ->
            case Belongs(T) of
                [B | _] -> {maps:update_with(B, fun(L) -> L ++ [O] end, [O], N), R};
                [] -> {N, R ++ [O]}
            end
        end, {#{}, []}, Overrides),
    {Nested, Rest}.

element_xml({Tag, Value}) when is_atom(Tag) ->
    element_xml({atom_to_list(Tag), Value});
element_xml({Tag, Value}) when is_integer(Value) ->
    ["<", tag(Tag), ">", integer_to_list(Value), "</", tag(Tag), ">"];
element_xml({"listen_socket", Value}) when is_list(Value) ->
    ["<listen-socket>", children_xml(Value), "</listen-socket>"];
element_xml({"mount", Value}) when is_list(Value) ->
    %% A <relay>'s <mount> is a scalar; a <mount> block carries child pairs.
    case is_block(Value) of
        false -> ["<mount>", Value, "</mount>"];
        true -> mount_block_xml(Value)
    end;
element_xml({Tag, Value}) when is_list(Value) ->
    case io_lib:printable_list(Value) andalso not lists:member(${, Value) of
        true -> ["<", Tag, ">", Value, "</", Tag, ">"];
        false -> ["<", Tag, ">", children_xml(Value), "</", Tag, ">"]
    end.

children_xml(Children) ->
    lists:flatten([element_xml(C) || C <- Children]).

%% A <mount> block: {type, "..."} becomes the type= attribute.
mount_block_xml(Value) ->
    Type = case proplists:get_value("type", Value, proplists:get_value(type, Value, undefined)) of
        undefined -> [];
        T -> [" type=\"", T, "\""]
    end,
    Body = [V || {K, _} = V <- Value, tag(K) =/= "type"],
    ["<mount", Type, ">", children_xml(Body), "</mount>"].

%% Connect to the station's listener.
-spec connect() -> {ok, gen_tcp:socket()} | {error, term()}.
connect() ->
    gen_tcp:connect({127, 0, 0, 1}, port(), [binary, {packet, raw}, {active, false}], 2000).

%% Read until the peer closes or Timeout passes with no data.
-spec recv_all(gen_tcp:socket(), timeout()) -> {ok, binary()} | {error, term()}.
recv_all(Sock, Timeout) ->
    recv_all(Sock, Timeout, <<>>).

recv_all(Sock, Timeout, Acc) ->
    case gen_tcp:recv(Sock, 0, Timeout) of
        {ok, Data} -> recv_all(Sock, Timeout, <<Acc/binary, Data/binary>>);
        {error, closed} -> {ok, Acc};
        {error, Reason} -> {error, Reason}
    end.

%% Open a source connection and complete the handshake.
-spec source(binary(), #{binary() => binary()}) -> {ok, gen_tcp:socket()} | {error, term()}.
source(Mount, Headers) ->
    {ok, S} = connect(),
    Hdr = [["ice-", K, ": ", V, "\r\n"] || {K, V} <- maps:to_list(Headers)],
    Pass = case ice_config:mount(Mount) of
        {ok, #{password := P}} -> P;
        _ -> maps:get(source_password, ice_config:get(auth), "hackme")
    end,
    ok = gen_tcp:send(S, ["SOURCE ", Mount, " ICE/1.0\r\n",
                          "Authorization: Basic ", b64("source:" ++ Pass), "\r\n",
                          "Content-Type: audio/mpeg\r\n", Hdr, "\r\n"]),
    case gen_tcp:recv(S, 0, 2000) of
        {ok, <<"HTTP/1.0 200 OK", _/binary>>} -> put({ice_source, Mount}, S), {ok, S};
        {ok, Bad} -> gen_tcp:close(S), {error, {source_rejected, Bad}};
        Other -> gen_tcp:close(S), Other
    end.

%% Send audio on the source socket a test opened for Mount.
-spec send_audio(binary(), binary()) -> ok.
send_audio(Mount, Bytes) ->
    gen_tcp:send(get({ice_source, Mount}), Bytes).

%% Open a listener connection and read the response head.
-spec listen(binary()) -> {ok, gen_tcp:socket()} | {error, term()}.
listen(Mount) ->
    {ok, S} = connect(),
    ok = gen_tcp:send(S, ["GET ", Mount, " HTTP/1.1\r\nHost: x\r\n\r\n"]),
    %% The first read can include the intro and burst. Leave every byte
    %% after the blank line in the socket for the listener assertions.
    ok = inet:setopts(S, [{packet, line}]),
    case gen_tcp:recv(S, 0, 2000) of
        {ok, <<"HTTP/1.0 200 OK\r\n">>} -> finish_listener_head(S);
        {ok, Bad} -> gen_tcp:close(S), {error, {source_rejected, Bad}};
        Other -> gen_tcp:close(S), Other
    end.

finish_listener_head(S) ->
    case gen_tcp:recv(S, 0, 2000) of
        {ok, <<"\r\n">>} ->
            ok = inet:setopts(S, [{packet, raw}]),
            {ok, S};
        {ok, _} -> finish_listener_head(S);
        Other -> gen_tcp:close(S), Other
    end.

%% Complete the Shoutcast v1 handshake: password line, ICY 200 OK, headers.
-spec shoutcast_source(binary()) -> {ok, gen_tcp:socket()} | {error, term()}.
shoutcast_source(_Mount) ->
    {ok, S} = connect(),
    ok = gen_tcp:send(S, <<"hackme\r\n">>),
    {ok, <<"ICY 200 OK\r\n">>} = gen_tcp:recv(S, 12, 2000),
    ok = gen_tcp:send(S, "icy-name: SC\r\nicy-br: 128\r\ncontent-type: audio/mpeg\r\n\r\n"),
    {ok, S}.

%% Port of the Nth listener socket (1-based).
-spec port(pos_integer()) -> inet:port_number().
port(N) ->
    lists:nth(N, ice_listener:ports()).

%% A throwaway self-signed certificate for TLS tests; returns the PEM path.
-spec self_signed_cert() -> file:filename().
self_signed_cert() ->
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"),
                        "ice-cert-" ++ os:getpid() ++ "-" ++ integer_to_list(erlang:unique_integer([positive, monotonic]))),
    ok = filelib:ensure_dir(filename:join(Dir, "x")),
    Path = filename:join(Dir, "cert.pem"),
    Cmd = lists:flatten(io_lib:format(
        "openssl req -x509 -newkey rsa:2048 -nodes -keyout ~s -out ~s -days 2 "
        "-subj '/CN=localhost' >/dev/null 2>&1", [Path, Path])),
    case os:cmd(Cmd) of
        "" -> Path;
        Err -> erlang:error({openssl_failed, Err})
    end.

%% Send a request line with extra headers and read the whole response.
-spec request(string(), [{string(), string()}]) -> {ok, binary()} | {error, term()}.
request(Line, Headers) ->
    case request_full(Line, Headers) of
        {ok, Status, Hdr, Body} -> {ok, <<Status/binary, "\r\n", (iolist_to_binary([[L, "\r\n"] || L <- Hdr]))/binary, "\r\n", Body/binary>>};
        Err -> Err
    end.

-spec request_full(string(), [{string(), string()}]) ->
    {ok, binary(), [binary()], binary()} | {error, term()}.
request_full(Line, Headers) ->
    {ok, S} = connect(),
    Hdr = [[K, ": ", V, "\r\n"] || {K, V} <- Headers],
    ok = gen_tcp:send(S, [Line, " HTTP/1.1\r\nHost: x\r\n", Hdr, "Connection: close\r\n\r\n"]),
    case recv_all(S, 2000) of
        {ok, Bin} ->
            gen_tcp:close(S),
            [Head, Body] = case binary:split(Bin, <<"\r\n\r\n">>) of
                [H, B] -> [H, B];
                [H] -> [H, <<>>]
            end,
            [StatusLine | HeaderLines] = binary:split(Head, <<"\r\n">>, [global]),
            {ok, StatusLine, HeaderLines, Body};
        Err ->
            gen_tcp:close(S),
            Err
    end.

%% A stub auth backend: accepts one POST per connection, records the
%% decoded form, and answers 200 with the given headers. Returns its URL.
-spec start_auth_server(#{string() => string()}) -> string().
start_auth_server(Headers) ->
    {ok, Listen} = gen_tcp:listen(0, [binary, {packet, raw}, {active, false}, {reuseaddr, true}]),
    {ok, Port} = inet:port(Listen),
    Parent = self(),
    Ref = make_ref(),
    spawn(fun() -> auth_accept(Listen, Headers, Parent, Ref) end),
    "http://127.0.0.1:" ++ integer_to_list(Port) ++ "/auth".

%% Posts land in the process dictionary of the process that started the
%% server, under a key derived from the URL's port.
post_key(Url) ->
    {auth_posts, lists:last(string:split(Url, ":"))}.

auth_accept(Listen, Headers, Parent, Ref) ->
    case gen_tcp:accept(Listen) of
        {ok, S} ->
            Pid = spawn(fun() -> auth_conn(S, Headers, Parent, Ref) end),
            gen_tcp:controlling_process(S, Pid),
            auth_accept(Listen, Headers, Parent, Ref);
        {error, _} -> ok
    end.

auth_conn(S, Headers, Parent, Ref) ->
    case read_http(S, <<>>) of
        {ok, Body} ->
            Post = maps:from_list(parse_qs(Body)),
            Parent ! {auth_post, Ref, Post},
            Hdr = [["HTTP/1.0 200 OK\r\n"], [[K, ": ", V, "\r\n"] || {K, V} <- maps:to_list(Headers)], "\r\n"],
            gen_tcp:send(S, Hdr),
            gen_tcp:close(S);
        _ ->
            gen_tcp:close(S)
    end.

read_http(S, Acc) ->
    case gen_tcp:recv(S, 0, 3000) of
        {ok, Data} ->
            Buf = <<Acc/binary, Data/binary>>,
            case binary:match(Buf, <<"\r\n\r\n">>) of
                {Pos, 4} ->
                    Head = binary:part(Buf, 0, Pos),
                    Body = binary:part(Buf, Pos + 4, byte_size(Buf) - Pos - 4),
                    case content_length(Head) of
                        N when byte_size(Body) >= N -> {ok, Body};
                        N -> read_http(S, Buf)
                    end;
                _ ->
                    read_http(S, Buf)
            end;
        _ ->
            {error, closed}
    end.

content_length(Head) ->
    case binary:match(Head, <<"Content-Length:">>) of
        {Pos, _} ->
            Line = binary:part(Head, Pos + 15, 20),
            case string:to_integer(string:trim(binary_to_list(Line))) of
                {N, _} -> N;
                _ -> 0
            end;
        nomatch -> 0
    end.

parse_qs(Bin) ->
    [{urldecode(K), urldecode(V)} || {K, V} <- [split_kv(P) || P <- binary:split(Bin, <<"&">>, [global]), P =/= <<>>]].

split_kv(P) ->
    case binary:split(P, <<"=">>) of
        [K, V] -> {K, V};
        [K] -> {K, <<>>}
    end.

urldecode(B) ->
    uri_string:percent_decode(B).

-spec last_auth_post(string()) -> map() | undefined.
last_auth_post(Url) ->
    Posts = [P || {auth_post, _, P} <- collect_posts()],
    case Posts of [] -> undefined; _ -> lists:last(Posts) end.

-spec await_auth_post(string(), binary()) -> map().
await_auth_post(_Url, Action) ->
    receive
        {auth_post, _, #{<<"action">> := Action} = P} -> P
    after 3000 -> erlang:error({no_auth_post, Action})
    end.

collect_posts() ->
    receive
        {auth_post, _, _} = M -> [M | collect_posts()]
    after 0 -> []
    end.

stop_auth_server(_Url) -> ok.

%% GET a path; returns {ok, whole response (head + body)}.
-spec get_body(string()) -> {ok, binary()} | {error, term()}.
get_body(Path) ->
    {ok, S} = connect(),
    ok = gen_tcp:send(S, ["GET ", Path, " HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"]),
    case recv_all(S, 2000) of
        {ok, Bin} -> gen_tcp:close(S), {ok, Bin};
        {error, _} = E -> gen_tcp:close(S), E
    end.

-spec b64(string()) -> binary().
b64(S) ->
    base64:encode(S).

-spec basic(string(), string()) -> {string(), string()}.
basic(User, Pass) ->
    {"Authorization", "Basic " ++ binary_to_list(base64:encode(User ++ ":" ++ Pass))}.

%% Poll F until it returns Expected, up to Tries times, 20 ms apart.
-spec await(fun(() -> term()), term(), non_neg_integer()) -> ok | no_return().
await(F, Expected, Tries) ->
    case F() of
        Expected -> ok;
        _ when Tries > 0 -> receive after 20 -> await(F, Expected, Tries - 1) end;
        Other -> erlang:error({await_failed, Expected, Other})
    end.

%% ------------------------------------------------------------------
%% Distribution, for every test that needs a peer.
%% ------------------------------------------------------------------

-define(DIST_LOCK, ice_test_distribution_lock).

%% eunit runs test modules concurrently, and net_kernel belongs to the whole
%% VM. Two modules each did "if distribution is down, start it": between one
%% module's check and its start the other started it, the second got
%% nodistribution, and every test that needed distribution was cancelled.
%% So the start is serialised through a named process, and a caller that
%% finds another already starting waits for it instead of failing.
%% A process that parks on a peer and forwards the first message it gets to
%% a pid on the origin. Exported so a peer can spawn it by MFA: a closure
%% from a test module is not in the peer's code.
-spec notify_probe(pid()) -> ok.
notify_probe(Test) ->
    receive M -> Test ! {probe_got, M} end,
    ok.

-spec ensure_distribution() -> ok | no_return().
ensure_distribution() ->
    case net_kernel:longnames() of
        ignored ->
            case whereis(?DIST_LOCK) of
                undefined ->
                    Parent = self(),
                    %% The owner monitors the caller that spawned it: if that
                    %% caller dies before it can release the lock, the owner
                    %% exits too and the name is freed, rather than every
                    %% later caller waiting out the budget and failing.
                    Owner = spawn(fun() ->
                                          Ref = monitor(process, Parent),
                                          receive
                                              stop_distribution_lock -> ok;
                                              {'DOWN', Ref, process, Parent, _} -> ok
                                          end
                                  end),
                    case catch register(?DIST_LOCK, Owner) of
                        true ->
                            Res = (catch net_kernel:start('station_test@localhost', #{name_domain => shortnames})),
                            Owner ! stop_distribution_lock,
                            case Res of
                                {ok, _} -> ok;
                                Other -> error({distribution_failed, Other})
                            end;
                        _ ->
                            %% the loser's owner is not the lock holder: let it
                            %% go rather than park a process in a receive
                            exit(Owner, kill),
                            wait_for_distribution(200)
                    end;
                _ ->
                    wait_for_distribution(200)
            end;
        _ ->
            ok
    end.

wait_for_distribution(0) -> error(distribution_never_came_up);
wait_for_distribution(N) ->
    case net_kernel:longnames() of
        ignored -> receive after 50 -> wait_for_distribution(N - 1) end;
        _ -> ok
    end.


%% ------------------------------------------------------------------
%% The peer node (cluster tests). The origin is the eunit node; the peer
%% is a separate Erlang node started with peer:start/1, running the same
%% ice application from the test build with its own config and port.
%% ------------------------------------------------------------------

-define(PEER, "station_peer").
-define(ORIGIN, 'station_test@localhost').

%% The peer's icecast.xml: the base config plus a cluster naming the
%% origin, and the fallback the cluster tests need (/live -> /fb). The
%% peer's config never changes, so the peer's application is never
%% restarted between tests. Returns {Path, Root} so the caller can clean up.
-spec write_peer_config() -> {file:filename(), file:filename()}.
write_peer_config() ->
    write_peer_config(?PEER).

%% The peer's config for a node named Name (the part before @).
-spec write_peer_config(string()) -> {file:filename(), file:filename()}.
write_peer_config(Name) ->
    Root = tmp_root(),
    %% ensure_dir, not make_dir: a temp dir from an earlier run is not a
    %% reason to cancel the suite. A collision was the flake, and a unique
    %% name alone does not cover a directory left by a previous VM.
    ok = filelib:ensure_dir(filename:join(Root, "x")),
    Path = filename:join(Root, "icecast.xml"),
    Xml = render([{cluster, [{node, atom_to_list(?ORIGIN)}]},
                  {mount, [{'mount-name', "/live"}, {'fallback-mount', "/fb"}]}],
                 filename:join(Root, "log"), filename:join(Root, "web"), filename:join(Root, "admin")),
    ok = file:write_file(Path, Xml),
    {Path, Root}.

%% Code paths the peer needs with -pa: the application's ebin, and this
%% module's own beam dir so the peer can run the helpers it is asked to
%% call by name (spawn_source/2).
-spec code_path() -> [string()].
code_path() ->
    [filename:join(code:lib_dir(App), "ebin") || App <- [ice, ice_ext]]
    ++ [filename:dirname(code:which(?MODULE))].

-spec peer_node() -> node().
peer_node() ->
    list_to_atom(?PEER ++ "@localhost").

%% Start the ice application on the peer node.
-spec start_app_on(node()) -> {ok, [atom()]}.
start_app_on(Node) ->
    {ok, _} = erpc:call(Node, application, ensure_all_started, [ice_ext]),
    %% Wait for the peer's station to connect back to the origin, so a
    %% test that starts at once finds the cluster formed.
    await(fun() -> lists:member(Node, nodes()) end, true, 500),
    {ok, [ice]}.

-spec peer_port() -> inet:port_number().
peer_port() ->
    erpc:call(peer_node(), ice_listener, port, []).

-spec peer_connect() -> {ok, gen_tcp:socket()} | {error, term()}.
peer_connect() ->
    gen_tcp:connect({127, 0, 0, 1}, peer_port(), [binary, {packet, raw}, {active, false}], 2000).

%% source/2, listen/1, request/2 and send_audio/2 against the peer.
-spec peer_source(binary(), #{binary() => binary()}) -> {ok, gen_tcp:socket()} | {error, term()}.
peer_source(Mount, Headers) ->
    case source_on(peer_node(), Mount, Headers) of
        {ok, S} = Ok ->
            %% The mount is live on the peer; the origin learns of it by
            %% message. Wait for that, so a test that acts on it from the
            %% origin does not race the announcement. A refusal is returned
            %% as it is: the name was already taken.
            ok = await(fun() -> ice_mount:whereis_mount(Mount) =/= undefined end, true, 400),
            Ok;
        Err ->
            Err
    end.

%% Listen on the peer, after the mount has been replicated there: the
%% announcement is a message, so a listener arriving in the first moments
%% would be told 404, as the spec requires.
-spec peer_listen(binary()) -> {ok, gen_tcp:socket()} | {error, term()}.
peer_listen(Mount) ->
    {ok, L, _Head} = peer_listen_head(Mount),
    {ok, L}.

%% Listen on the peer and return the response head with the socket, so a
%% test can assert on the head without reading it twice.
-spec peer_listen_head(binary()) -> {ok, gen_tcp:socket(), binary()} | {error, term()}.
peer_listen_head(Mount) ->
    peer_listen_head(Mount, <<>>).

%% peer_listen_head/1 with a User-Agent header (empty sends none).
-spec peer_listen_head(binary(), binary()) -> {ok, gen_tcp:socket(), binary()} | {error, term()}.
peer_listen_head(Mount, Agent) ->
    %% The announcement is a message between nodes; under a loaded suite
    %% (playout's real-time audio runs alongside) it can take a few
    %% seconds. Polled, so a healthy run returns as soon as it lands.
    ok = await(fun() -> erpc:call(peer_node(), ice_mount_registry, whereis, [Mount]) end,
               ice_mount:whereis_mount(Mount), 400),
    {ok, S} = peer_connect(),
    UA = case Agent of <<>> -> []; _ -> ["User-Agent: ", Agent, "\r\n"] end,
    ok = gen_tcp:send(S, ["GET ", Mount, " HTTP/1.1\r\nHost: x\r\n", UA, "\r\n"]),
    case gen_tcp:recv(S, 0, 2000) of
        {ok, <<"HTTP/1.0 200 OK", _/binary>> = Head} -> {ok, S, Head};
        {ok, Bad} -> gen_tcp:close(S), {error, {source_rejected, Bad}};
        Other -> gen_tcp:close(S), Other
    end.

-spec peer_request(string(), [{string(), string()}]) -> {ok, binary()} | {error, term()}.
peer_request(Line, Headers) ->
    case peer_request_full(Line, Headers) of
        {ok, Status, Hdr, Body} -> {ok, <<Status/binary, "\r\n", (iolist_to_binary([[L, "\r\n"] || L <- Hdr]))/binary, "\r\n", Body/binary>>};
        Err -> Err
    end.

-spec peer_request_full(string(), [{string(), string()}]) -> {ok, binary(), [binary()], binary()} | {error, term()}.
peer_request_full(Line, Headers) ->
    request_on(peer_port(), Line, Headers).

-spec send_peer_audio(binary(), binary()) -> ok.
send_peer_audio(Mount, Bytes) ->
    send_to_source(get({ice_peer_source, Mount}), Bytes).

%% Run Fun with the origin's station up, configured to cluster with the peer.
-spec with_peer_config([{atom() | string(), string() | [{atom() | string(), string()}]}], fun(() -> term())) -> term().
with_peer_config(Overrides, Fun) ->
    with_station([{cluster, [{node, ?PEER ++ "@localhost"}]} | Overrides], Fun).

%% Reconnect to the peer after a test disconnected the distribution,
%% and wait until erpc works again. Tries both directions: this node
%% calls connect_node, and the peer's ice_cluster retries on its timer.
-spec reconnect(node()) -> ok | {error, term()}.
reconnect(Node) ->
    Deadline = erlang:monotonic_time(millisecond) + 15000,
    reconnect(Node, Deadline).

reconnect(Node, Deadline) ->
    _ = net_kernel:connect_node(Node),
    %% erpc:call raises {erpc, noconnection} while the link is down.
    Reached = try erpc:call(Node, erlang, node, [], 2000) of
                 Node -> true;
                 _ -> false
             catch _:_ -> false end,
    case Reached orelse erlang:monotonic_time(millisecond) < Deadline of
        true when Reached -> ok;
        true -> receive after 200 -> reconnect(Node, Deadline) end;
        false -> {error, {reconnect_failed, Node}}
    end.

%% A third node that boots after the test's source is up: the late
%% joiner. Same code paths as the fixture's peer, its own name and
%% config. Returns its node name.
-spec start_late_peer() -> node() | no_return().
start_late_peer() ->
    Name = "station_late",
    Node = list_to_atom(Name ++ "@localhost"),
    {Config, Root} = write_peer_config(Name),
    {ok, _Peer, Node} = peer:start(#{name => Name, host => "localhost",
                                    args => ["-env", "ICE_CONFIG", Config] ++
                                             lists:append([["-pa", D] || D <- code_path()])}),
    put(ice_late_peer, Root),
    {ok, _} = start_app_on(Node),
    Node.

-spec stop_late_peer(node()) -> ok.
stop_late_peer(Node) ->
    catch peer:stop(Node),
    case get(ice_late_peer) of
        undefined -> ok;
        Root -> erase(ice_late_peer), file:del_dir_r(Root), ok
    end.

%% Listen for Mount on a given node's station; returns the head with it.
-spec listen_on_node(node(), binary()) -> {ok, gen_tcp:socket(), binary()} | {error, term()}.
listen_on_node(Node, Mount) ->
    Port = erpc:call(Node, ice_listener, port, []),
    ok = await(fun() -> erpc:call(Node, ice_mount_registry, whereis, [Mount]) end,
               ice_mount:whereis_mount(Mount), 200),
    {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {packet, raw}, {active, false}], 2000),
    ok = gen_tcp:send(S, ["GET ", Mount, " HTTP/1.1\r\nHost: x\r\n\r\n"]),
    case gen_tcp:recv(S, 0, 2000) of
        {ok, <<"HTTP/1.0 200 OK", _/binary>> = Head} -> {ok, S, Head};
        {ok, Bad} -> gen_tcp:close(S), {error, {source_rejected, Bad}};
        Other -> gen_tcp:close(S), Other
    end.

%% Sources a test started on the peer live in holder processes there,
%% linked to the test runner, which outlives every test; stop them here
%% so the next test finds the peer's mounts free.
stop_peer_sources() ->
    [begin
         Holder ! stop,
         catch erpc:call(peer_node(), erlang, exit, [Holder, kill])
     end
     || {{ice_peer_source, _}, Holder} <- get(), is_pid(Holder)],
    ok.

%% A source on a given node. The socket must be owned by a process that
%% lives on that node for as long as the source is up (a TCP socket closes
%% when its owner exits), so a holder process on the peer does the
%% handshake and then parks, sending audio on request.
source_on(Node, Mount, Headers) ->
    Pass = case ice_config:mount(Mount) of
        {ok, #{password := P}} -> P;
        _ -> maps:get(source_password, ice_config:get(auth), "hackme")
    end,
    Hdr = [["ice-", K, ": ", V, "\r\n"] || {K, V} <- maps:to_list(Headers)],
    Req = ["SOURCE ", Mount, " ICE/1.0\r\n",
           "Authorization: Basic ", b64("source:" ++ Pass), "\r\n",
           "Content-Type: audio/mpeg\r\n", Hdr, "\r\n"],
    %% spawn, not call: the holder parks, so the call must not wait. It
    %% links to Parent (the test) itself; a spawn_link here would link it
    %% to the erpc process, which exits at once and kills the source.
    Holder = erpc:call(Node, erlang, spawn, [?MODULE, spawn_source, [Req, self()]]),
    receive
        {source_up, Holder, ok} -> put({ice_peer_source, Mount}, Holder), {ok, Holder};
        {source_up, Holder, Other} -> {error, Other};
        {'EXIT', Holder, Reason} -> {error, {source_exit, Reason}}
    after 8000 -> erpc:call(Node, erlang, exit, [Holder, kill]), {error, timeout}
    end.

%% Runs on the peer: own the source socket, report the handshake to the
%% test, then relay audio until told to stop. Links back to the test so
%% the socket closes if the test process goes away.
spawn_source(Req, Parent) ->
    process_flag(trap_exit, true),
    link(Parent),
    Reply = case gen_tcp:connect({127, 0, 0, 1}, ice_listener:port(),
                                 [binary, {packet, raw}, {active, false}], 2000) of
                {ok, S} ->
                    ok = gen_tcp:send(S, Req),
                    R = case gen_tcp:recv(S, 0, 5000) of
                            {ok, <<"HTTP/1.0 200 OK", _/binary>>} -> ok;
                            {ok, Bad} -> {source_rejected, Bad};
                            Other -> Other
                        end,
                    Parent ! {source_up, self(), R},
                    case R of
                        ok -> source_loop(S);
                        _ -> gen_tcp:close(S)
                    end;
                E ->
                    Parent ! {source_up, self(), E}
            end,
    Reply.

source_loop(S) ->
    receive
        {send, Bytes} -> gen_tcp:send(S, Bytes), source_loop(S);
        stop -> gen_tcp:close(S);
        {'EXIT', _, _} -> gen_tcp:close(S)
    end.

%% Send audio to a source the test started on the peer.
-spec send_to_source(pid(), binary()) -> ok.
send_to_source(Holder, Bytes) ->
    Holder ! {send, Bytes},
    ok.

%% listen/1 against a given port (the peer's listener).
listen_on(Port, Mount) ->
    {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {packet, raw}, {active, false}], 2000),
    ok = gen_tcp:send(S, ["GET ", Mount, " HTTP/1.1\r\nHost: x\r\n\r\n"]),
    case gen_tcp:recv(S, 0, 2000) of
        {ok, <<"HTTP/1.0 200 OK", _/binary>>} -> {ok, S};
        {ok, Bad} -> gen_tcp:close(S), {error, {source_rejected, Bad}};
        Other -> gen_tcp:close(S), Other
    end.

%% request_full/2 against a given port.
request_on(Port, Line, Headers) ->
    {ok, S} = gen_tcp:connect({127, 0, 0, 1}, Port, [binary, {packet, raw}, {active, false}], 2000),
    Hdr = [[K, ": ", V, "\r\n"] || {K, V} <- Headers],
    ok = gen_tcp:send(S, [Line, " HTTP/1.1\r\nHost: x\r\n", Hdr, "Connection: close\r\n\r\n"]),
    case recv_all(S, 2000) of
        {ok, Bin} ->
            gen_tcp:close(S),
            [Head, Body] = case binary:split(Bin, <<"\r\n\r\n">>) of
                [H, B] -> [H, B];
                [H] -> [H, <<>>]
            end,
            [StatusLine | HeaderLines] = binary:split(Head, <<"\r\n">>, [global]),
            {ok, StatusLine, HeaderLines, Body};
        Err ->
            gen_tcp:close(S),
            Err
    end.

tmp_root() ->
    Root = os:getenv("TMPDIR", "/tmp"),
    %% Monotonic and unique, not wall-clock time: system_time/1 can repeat or
    %% step backwards, and two configs in one run then shared a directory.
    filename:join(Root, "ice-test-" ++ os:getpid() ++ "-"
                  ++ integer_to_list(erlang:unique_integer([positive, monotonic]))).

%% Runs on a node: send a mounts_request to the ice_cluster at Target,
%% with this node's ice_cluster as the asker (so the guard sees a peer).
-spec request_mounts_from(pid()) -> ok.
request_mounts_from(Target) ->
    Target ! {mounts_request, whereis(ice_cluster)},
    ok.

%% A free ephemeral TCP port on loopback.
-spec free_port() -> inet:port_number().
free_port() ->
    {ok, L} = gen_tcp:listen(0, [{ip, {127, 0, 0, 1}}]),
    {ok, P} = inet:port(L),
    ok = gen_tcp:close(L),
    P.

%% with_station/2 with the station bound to a chosen port, so a test can
%% stop and start it on the same port (a server restart).
-spec with_station_on(inet:port_number(), [{atom() | string(), string() | list()}], fun(() -> term())) -> term().
with_station_on(Port, Overrides, Fun) ->
    with_station([{listen_socket, [{port, Port}, {'bind-address', "127.0.0.1"}]} | Overrides], Fun).

%% Stop the station and start it again on the same config, as a server
%% restart does. Only valid inside with_station_on/3.
-spec restart_station(inet:port_number()) -> ok.
restart_station(_Port) ->
    ok = application:stop(ice),
    ok = application:stop(ice_ext),
    application:load(ice),
    {ok, _} = application:ensure_all_started(ice),
    {ok, _} = application:ensure_all_started(ice_ext),
    ok.
