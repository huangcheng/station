%%%-------------------------------------------------------------------
%% @doc One listener per <listen-socket>: owns the listen socket, accepts
%% in a linked process, and spawns an ice_client for every connection.
%% With shoutcast-mount a second socket on port+1 is opened.
%% @end
%%%-------------------------------------------------------------------
-module(ice_listener).

-define(NO_CERT, "a <ssl> listen-socket needs a certificate: <ssl-certificate> under <paths>").

-behaviour(gen_server).

-export([start_link/1, port/0, ports/0, code_change/3]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-define(TABLE, ice_listener_ports).

-record(state, {
    props :: map(),
    listen :: inet:socket() | ssl:sslsocket() | undefined,
    acceptor :: pid() | undefined,
    port :: inet:port_number()
}).

%% Props: #{port, bind, tls, shoutcast_mount} from <listen-socket>.
-spec start_link(map()) -> {ok, pid()} | {error, term()}.
start_link(Props) ->
    gen_server:start_link(?MODULE, Props, []).

%% Port of the first listener (the one stats and .m3u advertise).
-spec port() -> inet:port_number().
port() ->
    case ports() of
        [P | _] -> P;
        [] -> 0
    end.

-spec ports() -> [inet:port_number()].
ports() ->
    case ets:info(?TABLE) of
        undefined -> [];
        _ -> lists:sort([P || {P, _} <- ets:tab2list(?TABLE)])
    end.

init(Props) ->
    process_flag(trap_exit, true),
    Port = maps:get(port, Props, 8000),
    case listen(Port, Props) of
        {ok, Listen} ->
            {ok, Bound} = bound_port(Listen),
            ok = record(Bound),
            ice_log:info("listener: bound ~s:~B", [maps:get(bind_address, Props, "0.0.0.0"), Bound]),
            {ok, #state{props = Props, listen = Listen, acceptor = acceptor(Listen), port = Bound}};
        {error, Reason} ->
            {stop, {listen_failed, Port, Reason}}
    end.

%% Listeners record {Port, Pid} in a public ETS table owned by ice_sup's
%% ancestor so every listener can add itself; ports() reads it.
record(Port) ->
    ensure_table(),
    true = ets:insert(?TABLE, {Port, self()}),
    ok.


ensure_table() ->
    case ets:info(?TABLE) of
        undefined ->
            Owner = case whereis(ice_sup) of undefined -> self(); P -> P end,
            ets:new(?TABLE, [named_table, public, bag, {read_concurrency, true}, {heir, Owner, none}]),
            ok;
        _ ->
            ok
    end,
    ets:select_delete(?TABLE, [{{'$1', '_'}, [{'=<', '$1', {const, 0}}], [true]}]),
    ok.

listen(Port, #{tls := Tls} = Props) when Tls =:= "1"; Tls =:= 1 ->
    case bind_opt(maps:get(bind_address, Props, undefined)) of
        {ok, BindOpts} ->
            %% ssl:listen takes no family atom, only {ip, Address}.
            ssl:listen(Port, [O || O <- BindOpts, O =/= inet, O =/= inet6] ++ tls_opts(Props));
        Err ->
            Err
    end;
listen(Port, Props) ->
    case bind_opt(maps:get(bind_address, Props, undefined)) of
        {ok, BindOpts} ->
            Opts = BindOpts ++ [binary, {packet, raw}, {active, false}, {reuseaddr, true},
                                {backlog, 1024}, {send_timeout, 5000}, {send_timeout_close, true}],
            gen_tcp:listen(Port, Opts);
        {error, Reason} ->
            {error, Reason}
    end.

bind_opt(undefined) ->
    {ok, [inet]};
bind_opt(Bin) when is_binary(Bin) ->
    bind_opt(binary_to_list(Bin));
bind_opt(Str) ->
    case inet:parse_address(Str) of
        {ok, {_, _, _, _} = Ip} -> {ok, [inet, {ip, Ip}]};
        {ok, Ip} -> {ok, [inet6, {ip, Ip}]};
        _ -> {error, {invalid_bind, Str}}
    end.

tls_opts(_Props) ->
    Paths = ice_config:get(paths),
    Cert = maps:get(tls_certificate, Paths, undefined),
    %% A <ssl> listener with no certificate is refused, and says why,
    %% rather than passing an empty path to ssl:listen, which fails on
    %% {certfile, []} without a word about the element.
    case Cert of
        undefined -> error({tls_no_certificate, ?NO_CERT});
        "" -> error({tls_no_certificate, ?NO_CERT});
        _ -> ok
    end,
    %% An empty <ssl-allowed-ciphers/> is no list: {ciphers, []} would be
    %% refused by ssl:listen as an option error.
    Ciphers = case maps:get(tls_allowed_ciphers, Paths, undefined) of
                  "" -> undefined;
                  C -> C
              end,
    Base = [binary, {packet, raw}, {active, false}, {reuseaddr, true}, {backlog, 1024},
            {certfile, unicode:characters_to_list(Cert)}],
    case Ciphers of
        undefined -> Base;
        _ -> [{ciphers, unicode:characters_to_list(Ciphers)} | Base]
    end.

acceptor(Listen) ->
    Parent = self(),
    spawn_link(fun() -> accept(Listen, Parent) end).

accept(Listen, Parent) ->
    case transport(Listen) of
        ssl ->
            %% TLS: accept the TCP connection, then do the handshake in the
            %% connection's own process so a slow client cannot stall accepts.
            case ssl:transport_accept(Listen) of
                {ok, Sock} ->
                    {ok, Props} = gen_server:call(Parent, props),
                    Pid = spawn(fun() ->
                        case ssl:handshake(Sock, timer:seconds(10)) of
                            {ok, Tls} -> ice_client:serve(Tls, Props);
                            {error, _} -> ssl:close(Sock)
                        end
                    end),
                    %% The handshake must run in the owning process.
                    case ssl:controlling_process(Sock, Pid) of
                        ok -> ok;
                        {error, _} -> ssl:close(Sock)
                    end,
                    accept(Listen, Parent);
                {error, closed} -> ok;
                {error, Reason} -> exit(Reason)
            end;
        gen_tcp ->
            case gen_tcp:accept(Listen) of
                {ok, Sock} ->
                    {ok, Props} = gen_server:call(Parent, props),
                    %% The connection process must own the socket to recv/send.
                    Pid = spawn(fun() -> ice_client:serve(Sock, Props) end),
                    case gen_tcp:controlling_process(Sock, Pid) of
                        ok -> ok;
                        {error, _} -> gen_tcp:close(Sock)
                    end,
                    accept(Listen, Parent);
                {error, closed} -> ok;
                {error, Reason} -> exit(Reason)
            end
    end.

transport(S) when is_tuple(S), tuple_size(S) >= 1, element(1, S) =:= sslsocket -> ssl;
transport(_) -> gen_tcp.

bound_port(Listen) ->
    case transport(Listen) of
        ssl -> case ssl:sockname(Listen) of {ok, {_, P}} -> {ok, P}; E -> E end;
        gen_tcp -> inet:port(Listen)
    end.

handle_call(props, _From, #state{props = P} = State) -> {reply, {ok, P}, State};
handle_call(port, _From, #state{port = P} = State) -> {reply, P, State};
handle_call(_Request, _From, State) -> {reply, ok, State}.

handle_cast(_Msg, State) -> {noreply, State}.

handle_info({'EXIT', Pid, closed}, #state{acceptor = Pid} = State) ->
    {stop, listen_socket_closed, State};
handle_info({'EXIT', Pid, Reason}, #state{acceptor = Pid} = State) ->
    ice_log:warning("listener: accept error ~p; retrying", [Reason]),
    erlang:send_after(100, self(), accept),
    {noreply, State#state{acceptor = undefined}};
handle_info(accept, #state{acceptor = undefined, listen = Listen} = State) ->
    {noreply, State#state{acceptor = acceptor(Listen)}};
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, #state{listen = Listen, acceptor = Acc, port = Port}) ->
    try ets:delete_object(?TABLE, {Port, self()}) catch _:_ -> ok end,
    case Listen of
        undefined -> ok;
        _ ->
            %% OTP 27 does not parse a call as the module of a remote call.
            M = transport(Listen),
            M:close(Listen)
    end,
    case is_pid(Acc) of
        true -> exit(Acc, shutdown);
        false -> ok
    end,
    ok.

%%% Identity: no record state changed in this release.
-spec code_change(term(), term(), term()) -> {ok, term()}.
code_change(_OldVsn, State, _Extra) -> {ok, State}.
