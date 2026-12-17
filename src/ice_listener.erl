%%%-------------------------------------------------------------------
%% @doc One listener per <listen-socket>: owns the listen socket, accepts
%% in a linked process, and spawns an ice_client for every connection.
%% With shoutcast-mount a second socket on port+1 is opened.
%% @end
%%%-------------------------------------------------------------------
-module(ice_listener).

-behaviour(gen_server).

-export([start_link/1, port/0, ports/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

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
    lists:sort([P || {_, P} <- listeners()]).

listeners() ->
    Len = length("ice_listener_"),
    [{N, list_to_integer(lists:nthtail(Len, atom_to_list(N)))}
     || N <- registered(), lists:prefix("ice_listener_", atom_to_list(N))].

init(Props) ->
    process_flag(trap_exit, true),
    Port = maps:get(port, Props, 8000),
    case listen(Port, Props) of
        {ok, Listen} ->
            {ok, Bound} = inet:port(Listen),
            true = register(listener_name(Bound), self()),
            ice_log:info("listener: bound ~s:~B", [maps:get(bind_address, Props, "0.0.0.0"), Bound]),
            {ok, #state{props = Props, listen = Listen, acceptor = acceptor(Listen), port = Bound}};
        {error, Reason} ->
            {stop, {listen_failed, Port, Reason}}
    end.

listener_name(Port) ->
    list_to_atom("ice_listener_" ++ integer_to_list(Port)).

listen(Port, #{tls := Tls} = Props) when Tls =:= "1"; Tls =:= 1 ->
    Opts = tls_opts(Props),
    ssl:listen(Port, Opts);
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
    [binary, {packet, raw}, {active, false}, {reuseaddr, true}, {backlog, 1024},
     {certfile, unicode:characters_to_list(Cert)}].

acceptor(Listen) ->
    Parent = self(),
    spawn_link(fun() -> accept(Listen, Parent) end).

accept(Listen, Parent) ->
    T = transport(Listen),
    case T:accept(Listen) of
        {ok, Sock} ->
            {ok, Props} = gen_server:call(Parent, props),
            %% Each connection gets its own process so the acceptor keeps
            %% accepting. Not linked: a client crash must not kill the listener.
            spawn(fun() -> ice_client:serve(Sock, Props) end),
            accept(Listen, Parent);
        {error, closed} ->
            ok;
        {error, Reason} ->
            exit(Reason)
    end.

transport({_sslsocket, _, _, _}) -> ssl;
transport(_) -> gen_tcp.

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

terminate(_Reason, #state{listen = Listen, acceptor = Acc}) ->
    case Listen of
        undefined -> ok;
        _ -> (transport(Listen)):close(Listen)
    end,
    case is_pid(Acc) of
        true -> exit(Acc, shutdown);
        false -> ok
    end,
    ok.
