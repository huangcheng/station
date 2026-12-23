%%%-------------------------------------------------------------------
%% @doc Master-slave relay, aligned to Icecast 2.4.4 slave.c: every
%% master-update-interval, GET /admin/streamlist.txt on the master with
%% the relay credentials and keep a specific relay for each mount named.
%% @end
%%%-------------------------------------------------------------------
-module(ice_relay_master).

-behaviour(gen_server).

-export([start_link/1, code_change/3]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-define(STREAMLIST, "/admin/streamlist.txt").

-record(master, {
    server :: string(),
    port :: inet:port_number(),
    interval :: pos_integer(),
    username :: string(),
    password :: string(),
    on_demand = false :: boolean(),
    known = #{} :: #{binary() => pid()}
}).

-spec start_link(map()) -> {ok, pid()} | {error, term()}.
start_link(M) ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, M, []).

init(M) ->
    process_flag(trap_exit, true),
    R = #master{server = maps:get(master_server, M, "127.0.0.1"),
                port = maps:get(master_server_port, M, 8000),
                interval = max(1, maps:get(master_update_interval, M, 120)),
                username = maps:get(master_username, M, "relay"),
                password = maps:get(master_password, M, ""),
                on_demand = flag(maps:get(relays_on_demand, M, "0"))},
    self() ! refresh,
    {ok, R}.

flag("1") -> true;
flag(1) -> true;
flag(true) -> true;
flag(_) -> false.

handle_call(_Request, _From, S) -> {reply, ok, S}.
handle_cast(_Msg, S) -> {noreply, S}.

handle_info(refresh, S) ->
    case streamlist(S) of
        {ok, Mounts} ->
            sync(S, Mounts);
        {error, Reason} ->
            ice_log:warning("relay master: ~s:~B streamlist failed: ~p",
                            [S#master.server, S#master.port, Reason])
    end,
    erlang:send_after(timer:seconds(S#master.interval), self(), refresh),
    {noreply, S#master{on_demand = S#master.on_demand}};
handle_info({'EXIT', Pid, _}, #master{known = K} = S) ->
    {noreply, S#master{known = maps:filter(fun(_, P) -> P =/= Pid end, K)}};
handle_info(_Info, S) ->
    {noreply, S}.

terminate(_Reason, _S) ->
    ok.

%% Start a relay for every newly seen mount. Mounts that vanish from the
%% master are left to their own reconnect logic, as Icecast does.
sync(S, Mounts) ->
    New = [M || M <- Mounts, not maps:is_key(M, S#master.known)],
    Known = lists:foldl(fun(M, Acc) ->
        Props = #{server => S#master.server, port => S#master.port, mount => M,
                  username => S#master.username, password => S#master.password,
                  on_demand => case S#master.on_demand of true -> "1"; false -> "0" end},
        case ice_relay:start_specific(node(), Props) of
            {ok, Pid} -> erlang:link(Pid), Acc#{M => Pid};
            _ -> Acc
        end
    end, S#master.known, New),
    S#master{known = Known}.

%% GET /admin/streamlist.txt with the relay credentials; one mount per line.
streamlist(S) ->
    Auth = base64:encode(lists:flatten([S#master.username, ":", S#master.password])),
    Req = ["GET ", ?STREAMLIST, " HTTP/1.0\r\nHost: ", S#master.server,
           "\r\nAuthorization: Basic ", Auth, "\r\n\r\n"],
    case gen_tcp:connect(S#master.server, S#master.port, [binary, {packet, raw}, {active, false}], 3000) of
        {ok, Sock} ->
            try
                ok = gen_tcp:send(Sock, Req),
                read_all(Sock, <<>>)
            after
                gen_tcp:close(Sock)
            end;
        {error, Reason} ->
            {error, Reason}
    end.

read_all(Sock, Acc) ->
    case gen_tcp:recv(Sock, 0, 3000) of
        {ok, Data} -> read_all(Sock, <<Acc/binary, Data/binary>>);
        {error, closed} -> parse(Acc);
        {error, Reason} -> {error, Reason}
    end.

parse(Bin) ->
    case binary:split(Bin, <<"\r\n\r\n">>) of
        [<<"HTTP/1.", _:8, " 200", _/binary>>, Body] ->
            {ok, [L || L <- binary:split(Body, <<"\n">>, [global, trim_all]), L =/= <<>>]};
        [Status, _] ->
            {error, {master_rejected, Status}};
        _ ->
            {error, bad_response}
    end.

%%% Identity: no record state changed in this release.
-spec code_change(term(), term(), term()) -> {ok, term()}.
code_change(_OldVsn, State, _Extra) -> {ok, State}.
