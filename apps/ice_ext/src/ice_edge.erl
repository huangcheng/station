%%% Managed nodes need a renewable grant. Draining stops new local listener
%%% sockets. An origin keeps playing locally even when isolated from peers.
-module(ice_edge).
-behaviour(gen_server).

-export([start_link/0, enabled/0, admit_listener/0, connected/0, status/0, grant/1]).
-export([admit_source/0, verify_peer/3]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(LEASE_MS, 20000).

-spec enabled() -> boolean().
enabled() -> role() =/= unmanaged.

role() ->
    case os:getenv("STATION_MANAGED_ROLE", "") of
        "" ->
            case os:getenv("STATION_MANAGED_EDGE") of
                "1" -> edge;
                _ -> unmanaged
            end;
        "edge" -> edge;
        "origin" -> origin;
        "hybrid" -> hybrid;
        _ -> error(invalid_managed_role)
    end.

-spec admit_source() -> boolean().
admit_source() -> role() =/= edge.

%% Optional OTP distribution TLS server callback. Keep normal certificate
%% validation and also refuse inbound joins without an active local grant.
-spec verify_peer(term(), term(), term()) -> {fail | unknown | valid, term()}.
verify_peer(_, {bad_cert, _} = Reason, _) -> {fail, Reason};
verify_peer(_, {extension, _}, S) -> {unknown, S};
verify_peer(_, valid, S) -> {valid, S};
verify_peer(_, valid_peer, S) ->
    case enabled() andalso connected() of
        true -> {valid, S};
        false -> {fail, isolated}
    end.

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() -> gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-spec admit_listener() -> boolean().
admit_listener() ->
    case whereis(?MODULE) of
        undefined -> false;
        Pid ->
            %% A restarted gate must never leave an untracked socket playing.
            erlang:monitor(process, Pid, [{tag, admission_down}]),
            gen_server:call(Pid, admit)
    end.

-spec connected() -> boolean().
connected() ->
    case ets:whereis(?MODULE) of
        undefined -> not enabled();
        Table ->
            case ets:lookup(Table, grant) of
                [{grant, Deadline}] -> Deadline > erlang:monotonic_time(millisecond);
                [] -> false
            end
    end.

-spec status() -> map() | null.
status() ->
    case whereis(?MODULE) of
        undefined -> null;
        Pid -> gen_server:call(Pid, status)
    end.

-spec grant(active | draining | isolated) -> map().
grant(Mode) -> gen_server:call(?MODULE, {grant, Mode}).

init([]) ->
    ets:new(?MODULE, [named_table, protected, {read_concurrency, true}]),
    ok = ice_hooks:register(?MODULE, [admit_listener, admit_source]),
    isolate(),
    {ok, #{mode => isolated, role => role(), timer => undefined, listeners => #{}}}.

handle_call(status, _, S) ->
    {reply, snapshot(S), S};
handle_call(admit, _, #{role := origin} = S) ->
    {reply, false, S};
handle_call(admit, {Pid, _}, #{mode := active, listeners := Clients} = S) ->
    case connected() of
        false -> {reply, false, S};
        true ->
            Ref = erlang:monitor(process, Pid),
            {reply, true, S#{listeners => Clients#{Ref => Pid}}}
    end;
handle_call(admit, _, S) ->
    {reply, false, S};
handle_call({grant, Mode}, _, #{timer := Old} = S) ->
    case Old of undefined -> ok; _ -> erlang:cancel_timer(Old) end,
    Next = case Mode of
        isolated -> withdraw(S);
        _ ->
            WasOnline = connected(),
            ets:insert(?MODULE, {grant, erlang:monotonic_time(millisecond) + ?LEASE_MS}),
            case {WasOnline, whereis(ice_cluster)} of
                {false, Pid} when is_pid(Pid) -> Pid ! connect;
                _ -> ok
            end,
            S#{mode => Mode, timer => erlang:start_timer(?LEASE_MS, self(), expire)}
    end,
    {reply, snapshot(Next), Next}.

handle_info({timeout, Ref, expire}, #{timer := Ref} = S) ->
    {noreply, withdraw(S)};
handle_info({timeout, _, expire}, S) ->
    {noreply, S};
handle_info({'DOWN', Ref, process, _, _}, #{listeners := Clients} = S) ->
    {noreply, S#{listeners => maps:remove(Ref, Clients)}}.

handle_cast(_Msg, S) -> {noreply, S}.
terminate(_Reason, _S) -> ok.
code_change(_Old, S, _Extra) -> {ok, S}.

snapshot(#{mode := Mode, role := Role, listeners := Clients}) ->
    #{mode => Mode, role => Role, listeners => map_size(Clients)}.

withdraw(#{listeners := Clients} = S) ->
    ets:delete(?MODULE, grant),
    maps:foreach(fun(_, Pid) -> Pid ! kick end, Clients),
    isolate(),
    S#{mode => isolated, timer => undefined}.

isolate() ->
    [erlang:disconnect_node(N) || N <- nodes()],
    ok.
