%%%-------------------------------------------------------------------
%% @doc Pull relaying, aligned to Icecast 2.4.4 slave.c and the docs'
%% <relay> and master-* settings. A relay is a client of the upstream
%% (a listener, with the relay credentials) that feeds a local mount
%% through the normal source path, so listeners see it as a source whose
%% source_ip is the upstream server.
%% @end
%%%-------------------------------------------------------------------
-module(ice_relay).

-behaviour(gen_server).

-export([start_link/1, start_specific/2, start_master/0, relays/0, wake/1, code_change/3, credentials/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-define(RETRY_MS, 5000).
-define(STREAMLIST, "/admin/streamlist.txt").

-record(relay, {
    server :: string(),
    port :: inet:port_number(),
    mount :: binary(),
    local_mount :: binary(),
    username :: undefined | string(),
    password :: undefined | string(),
    shoutcast_metadata = false :: boolean(),
    on_demand = false :: boolean(),
    %% dynamic
    socket :: gen_tcp:socket() | undefined,
    mount_pid :: pid() | undefined,
    %% the process that connects and reads, while it lives
    puller :: pid() | undefined,
    pulling = false :: boolean()
}).

%% ------------------------------------------------------------------
%% API
%% ------------------------------------------------------------------

%% One child per configured <relay>. Props keys are underscored XML tags.
-spec start_link(map()) -> {ok, pid()} | {error, term()}.
start_link(Props) ->
    gen_server:start_link(?MODULE, Props, []).

%% Start a specific relay at runtime (tests, admin).
-spec start_specific(pid() | node(), map()) -> {ok, pid()} | {error, term()}.
start_specific(Node, Props) ->
    sup_start(Node, Props).

%% Master-slave: poll the master's streamlist every master-update-interval
%% and keep a relay for every mount it names.
-spec start_master() -> {ok, pid()} | ignore.
start_master() ->
    case ice_config:get(master) of
        M when map_size(M) > 0 ->
            Child = #{id => ice_relay_master, start => {ice_relay_master, start_link, [M]},
                      restart => permanent, shutdown => 5000, type => worker},
            case supervisor:start_child(ice_relay_sup, Child) of
                {ok, Pid} -> {ok, Pid};
                {error, {already_started, Pid}} -> {ok, Pid};
                E -> E
            end;
        _ ->
            ignore
    end.

sup_start(_Node, Props) ->
    R = from_props(Props),
    Child = #{id => {ice_relay, R#relay.local_mount}, start => {ice_relay, start_link, [R]},
              restart => permanent, shutdown => 5000, type => worker},
    case supervisor:start_child(ice_relay_sup, Child) of
        {ok, Pid} -> {ok, Pid};
        {error, {already_started, Pid}} -> {ok, Pid};
        E -> E
    end.

relay_default(Key) ->
    Auth = ice_config:get(auth),
    case maps:get(Key, Auth, undefined) of
        undefined -> undefined;
        V -> unicode:characters_to_list(V)
    end.

%% A credential from the config, as a string. A numeric-looking
%% <username> or <password> arrives as an integer, which would raise in
%% the header.
cred_string(I) when is_integer(I) -> integer_to_list(I);
cred_string(B) when is_binary(B) -> binary_to_list(B);
cred_string(S) when is_list(S) -> S;
cred_string(undefined) -> "".

%% The username and password a relay with these props would send, for
%% a test: the record is this module's own.
-spec credentials(map()) -> {string() | undefined, string() | undefined}.
credentials(Props) ->
    R = from_props(Props),
    {R#relay.username, R#relay.password}.

from_props(Props) ->
    R = #relay{server = maps:get(server, Props, "127.0.0.1"),
               port = maps:get(port, Props, 8000),
               mount = bin(maps:get(mount, Props, "/")),
               local_mount = bin(maps:get(local_mount, Props, maps:get(mount, Props, "/"))),
               %% A relay that names no credentials uses the station's
               %% <relay-user> and <relay-password>, as Icecast's do.
               %% "relay" when the station names no user: the name its
               %% peer's server expects by default, so the two sides agree
               username = case maps:find(username, Props) of
                             {ok, U} -> cred_string(U);
                             error -> case relay_default(relay_user) of
                                          undefined -> "relay";
                                          U -> U
                                      end
                         end,
               %% A password that is set nowhere is "": a relay with a
               %% username but no password still builds its header and is
               %%  refused by the upstream, which it reports and retries.
               password = case maps:find(password, Props) of
                             {ok, P} -> cred_string(P);
                             error -> case relay_default(relay_password) of
                                         undefined -> "";
                                         P -> P
                                     end
                         end,
               shoutcast_metadata = flag(maps:get(relay_shoutcast_metadata, Props, "1")),
               on_demand = flag(maps:get(on_demand, Props, "0"))},
    R.

%% A listener asked for an on-demand relay's local mount: start pulling.
-spec wake(binary()) -> boolean().
wake(LocalMount) ->
    %% A relay child that is restarting is listed with pid undefined, and
    %% one may exit between the listing and the call: neither may take
    %% the listener's process down, which is asking on its behalf.
    Relays = [P || {{ice_relay, _}, P, _, _} <- supervisor:which_children(ice_relay_sup), is_pid(P)],
    Woken = [P || P <- Relays, relay_state(P) =:= {ok, LocalMount}],
    case Woken of
        [] -> false;
        [P | _] -> gen_server:cast(P, wake), true
    end.

relay_state(P) ->
    try gen_server:call(P, state, 1000)
    catch exit:_ -> undefined end.

relays() ->
    [P || {_, P, _, _} <- supervisor:which_children(ice_relay_sup)].

bin(B) when is_binary(B) -> B;
bin(S) -> unicode:characters_to_binary(S).

flag("1") -> true;
flag(1) -> true;
flag(true) -> true;
flag(_) -> false.

%% ------------------------------------------------------------------

init(Props) when is_map(Props) ->
    %% A configured <relay> arrives as its option map.
    init_from(from_props(Props));
init(R) when is_record(R, relay) ->
    init_from(R).

init_from(R) ->
    process_flag(trap_exit, true),
    case R#relay.on_demand of
        false -> self() ! pull;
        true -> ok
    end,
    {ok, R}.

handle_call(state, _From, R) ->
    {reply, {ok, R#relay.local_mount}, R};
handle_call(_Request, _From, R) ->
    {reply, ok, R}.

handle_cast(wake, #relay{on_demand = true, pulling = false} = R) ->
    {noreply, connect(R)};
handle_cast(_Msg, R) ->
    {noreply, R}.

handle_info(pull, #relay{pulling = false} = R) ->
    {noreply, connect(R)};
handle_info({relay_connected, Sock, Headers}, R) ->
    {noreply, connected(Sock, Headers, R)};
handle_info({relay_data, Data}, #relay{mount_pid = MP} = R) when is_pid(MP) ->
    _ = ice_mount:push(R#relay.local_mount, Data),
    {noreply, R};
handle_info({relay_closed, Reason}, R) ->
    ice_log:info("relay: ~ts closed (~p); retrying in ~Bs", [R#relay.local_mount, Reason, ?RETRY_MS div 1000]),
    {noreply, schedule(R#relay{socket = undefined, mount_pid = undefined,
                                      puller = undefined, pulling = false})};
handle_info({'EXIT', MP, _}, #relay{mount_pid = MP} = R) ->
    %% The local mount died: tear down the pull and start over.
    _ = close_socket(R#relay.socket),
    {noreply, schedule(R#relay{socket = undefined, mount_pid = undefined,
                                      puller = undefined, pulling = false})};
handle_info({'EXIT', P, Reason}, #relay{puller = P} = R) ->
    %% The pull process died without reporting, on a fault of its own.
    %% Swallowing this left pulling set, and the relay never retried.
    ice_log:error("relay: ~ts pull failed: ~p; retrying in ~Bs",
                  [R#relay.local_mount, Reason, ?RETRY_MS div 1000]),
    _ = close_socket(R#relay.socket),
    {noreply, schedule(R#relay{socket = undefined, mount_pid = undefined,
                               puller = undefined, pulling = false})};
handle_info(retry, #relay{pulling = false} = R) ->
    case R#relay.on_demand of
        true -> {noreply, R};   %% on-demand relays only pull when a listener asks
        false -> {noreply, connect(R)}
    end;
handle_info(_Info, R) ->
    {noreply, R}.

terminate(_Reason, R) ->
    _ = close_socket(R#relay.socket),
    ok.

schedule(R) ->
    erlang:send_after(?RETRY_MS, self(), retry),
    R.

close_socket(undefined) -> ok;
close_socket(S) -> try gen_tcp:close(S) catch _:_ -> ok end.

%% ------------------------------------------------------------------
%% The pull itself runs in a linked helper process so this gen_server
%% never blocks on the upstream.
%% ------------------------------------------------------------------

connect(R) ->
    Parent = self(),
    Spawn = fun() ->
        case gen_tcp:connect(R#relay.server, R#relay.port,
                             [binary, {packet, raw}, {active, false}, {send_timeout, 5000}], 3000) of
            {ok, Sock} ->
                Host = lists:flatten([R#relay.server, ":", integer_to_list(R#relay.port)]),
                Auth = case R#relay.username of
                    undefined -> [];
                    U -> ["Authorization: Basic ",
                          base64:encode(lists:flatten([U, ":", R#relay.password])), "\r\n"]
                end,
                Meta = case R#relay.shoutcast_metadata of
                    true -> "Icy-MetaData: 1\r\n";
                    false -> ""
                end,
                Req = ["GET ", R#relay.mount, " HTTP/1.0\r\nHost: ", Host, "\r\n", Auth, Meta, "\r\n"],
                case gen_tcp:send(Sock, Req) of
                    ok ->
                        case read_head(Sock, <<>>) of
                            {ok, <<"HTTP/1.", _:8, " 200", _/binary>>, Headers, Body} ->
                                Parent ! {relay_connected, Sock, Headers},
                                case Body of <<>> -> ok; _ -> Parent ! {relay_data, Body} end,
                                pump(Sock, Parent);
                            {ok, Status, _} ->
                                Parent ! {relay_closed, {upstream_status, Status}},
                                gen_tcp:close(Sock);
                            Err ->
                                Parent ! {relay_closed, Err},
                                gen_tcp:close(Sock)
                        end;
                    Err ->
                        Parent ! {relay_closed, Err},
                        gen_tcp:close(Sock)
                end;
            {error, Reason} ->
                Parent ! {relay_closed, Reason}
        end
    end,
    Pid = spawn_link(Spawn),
    R#relay{pulling = true, puller = Pid}.

%% Read until the end of the response head; returns the status line and
%% whatever body bytes arrived with it.
read_head(Sock, Acc) ->
    case gen_tcp:recv(Sock, 0, 3000) of
        {ok, Data} ->
            Buf = <<Acc/binary, Data/binary>>,
            case binary:split(Buf, <<"\r\n\r\n">>) of
                [Head, Rest] ->
                    [Status | Lines] = binary:split(Head, <<"\r\n">>, [global]),
                    Headers = [begin
                                 [K, V] = binary:split(L, <<":">>),
                                 {string:lowercase(string:trim(K)), string:trim(V)}
                             end || L <- Lines, binary:match(L, <<":">>) =/= nomatch],
                    {ok, Status, Headers, Rest};
                [_] ->
                    read_head(Sock, Buf)
            end;
        {error, E} ->
            {error, E}
    end.

pump(Sock, Parent) ->
    case gen_tcp:recv(Sock, 0, infinity) of
        {ok, Data} ->
            Parent ! {relay_data, Data},
            pump(Sock, Parent);
        {error, Reason} ->
            Parent ! {relay_closed, Reason}
    end.

%% The upstream accepted us: attach a local mount fed by this relay and
%% forward the first bytes (if any came with the head).
%% The local mount carries the upstream's icy-* headers as its stats, plus
%% source_ip = the upstream and user_agent = Relay, as the docs describe.
-spec connected(gen_tcp:socket(), [{binary(), binary()}], #relay{}) -> #relay{}.
connected(Sock, Headers, #relay{local_mount = LM} = R) ->
    %% A listener response carries icy-* headers; the source stats are the
    %% same names with the ice- prefix, as a relayed source would have sent.
    Upstream = maps:from_list([{<<"ice-", (binary:part(K, 4, byte_size(K) - 4))/binary>>, V}
                               || {K, V} <- Headers,
                                  byte_size(K) > 4, binary:part(K, 0, 4) =:= <<"icy-">>]),
    ContentType = proplists:get_value(<<"content-type">>, Headers, <<"audio/mpeg">>),
    Props = maps:merge(Upstream, #{
        <<"source_ip">> => unicode:characters_to_binary(R#relay.server),
        <<"user_agent">> => <<"Relay">>,
        <<"content-type">> => ContentType,
        <<"ice-name">> => maps:get(<<"ice-name">>, Upstream, LM)}),
    %% Returns the record, as connect/1 and schedule/1 do: the caller
    %% makes the reply. Returning a reply tuple here wrapped it twice,
    %% and the relay crashed on its next message.
    case ice_mount:attach(LM, self(), Props, relay) of
        {ok, MP} ->
            R#relay{socket = Sock, mount_pid = MP};
        {error, mount_in_use} ->
            ice_log:warning("relay: local mount ~ts already in use", [LM]),
            _ = gen_tcp:close(Sock),
            schedule(R#relay{pulling = false})
    end.

%%% Identity: no record state changed in this release.
-spec code_change(term(), term(), term()) -> {ok, term()}.
code_change(_OldVsn, State, _Extra) -> {ok, State}.
