%%%-------------------------------------------------------------------
%% @doc One process per live mount. Owns the ring buffer used for
%% burst-on-connect, the subscriber set, and the source's identity.
%% Subscribers receive {audio, Bytes}, {title, Title} and {mount_down, M}.
%% @end
%%%-------------------------------------------------------------------
-module(ice_mount).

-behaviour(gen_server).

-export([start_link/3, attach/3, detach/1, push/2, subscribe/2, unsubscribe/2,
         listeners/1, listener_count/1, set_title/2, title/1, whereis_mount/1, ping/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-define(TABLE, ice_mounts).

-record(state, {
    mount :: binary(),
    source :: pid(),
    ring = queue:new() :: queue:queue(binary()),
    ring_bytes = 0 :: non_neg_integer(),
    burst_size :: pos_integer(),
    subscribers = #{} :: #{pid() => {Id :: pos_integer(), reference()}},
    next_id = 1 :: pos_integer(),
    title = <<>> :: binary()
}).

%% ------------------------------------------------------------------
%% Lifecycle
%% ------------------------------------------------------------------

%% Called by ice_mount_sup. Registers as ice_mount_<name>.
-spec start_link(binary(), pid(), #{binary() => binary()}) -> {ok, pid()} | {error, term()}.
start_link(Mount, Source, Props) ->
    gen_server:start_link(?MODULE, [Mount, Source, Props], []).

%% Attach a source to Mount. Fails if a source is already attached.
-spec attach(binary(), pid(), #{binary() => binary()}) -> {ok, pid()} | {error, mount_in_use | term()}.
attach(Mount, Source, Props) ->
    case whereis_mount(Mount) of
        undefined ->
            case supervisor:start_child(ice_mount_sup, [Mount, Source, Props]) of
                {ok, Pid} ->
                    case ice_mount_registry:register(Mount, Pid) of
                        {ok, _} -> {ok, Pid};
                        {error, _} -> gen_server:stop(Pid, shutdown, infinity), {error, mount_in_use}
                    end;
                Error ->
                    {error, Error}
            end;
        _ ->
            {error, mount_in_use}
    end.

-spec detach(binary()) -> ok.
detach(Mount) ->
    case whereis_mount(Mount) of
        undefined -> ok;
        Pid -> gen_server:stop(Pid, shutdown, infinity)
    end.

-spec whereis_mount(binary()) -> pid() | undefined.
whereis_mount(Mount) ->
    ice_mount_registry:whereis(Mount).

-spec ping(binary()) -> pong.
ping(Mount) ->
    gen_server:call(whereis_mount(Mount), ping).

%% ------------------------------------------------------------------
%% Source side
%% ------------------------------------------------------------------

%% Append audio. Every subscriber gets {audio, Bytes}.
-spec push(binary(), binary()) -> ok.
push(Mount, Bytes) when is_binary(Bytes) ->
    case whereis_mount(Mount) of
        undefined -> {error, no_mount};
        Pid -> gen_server:cast(Pid, {audio, Bytes}), ok
    end.

-spec set_title(binary(), binary()) -> ok.
set_title(Mount, Title) ->
    case whereis_mount(Mount) of
        undefined -> {error, no_mount};
        Pid -> gen_server:cast(Pid, {title, Title}), ok
    end.

-spec title(binary()) -> binary().
title(Mount) ->
    case whereis_mount(Mount) of
        undefined -> <<>>;
        Pid -> gen_server:call(Pid, title)
    end.

%% ------------------------------------------------------------------
%% Listener side
%% ------------------------------------------------------------------

%% Subscribe Pid. Returns the burst (ring contents) and the mount's stats
%% props. Refuses with full at max_listeners.
-spec subscribe(binary(), pid()) -> {ok, Id :: pos_integer(), Burst :: binary(), Props :: map()} |
                                    {error, full | no_mount}.
subscribe(Mount, Pid) ->
    case whereis_mount(Mount) of
        undefined -> {error, no_mount};
        MountPid -> gen_server:call(MountPid, {subscribe, Pid})
    end.

-spec unsubscribe(binary(), pid()) -> ok.
unsubscribe(Mount, Pid) ->
    case whereis_mount(Mount) of
        undefined -> ok;
        P -> gen_server:cast(P, {unsubscribe, Pid})
    end.

-spec listeners(binary()) -> [{pos_integer(), pid()}].
listeners(Mount) ->
    case whereis_mount(Mount) of
        undefined -> [];
        Pid -> gen_server:call(Pid, listeners)
    end.

-spec listener_count(binary()) -> non_neg_integer().
listener_count(Mount) ->
    case whereis_mount(Mount) of
        undefined -> 0;
        Pid -> gen_server:call(Pid, listener_count)
    end.

%% ------------------------------------------------------------------

init([Mount, Source, Props]) ->
    process_flag(trap_exit, true),
    #{burst_size := Burst, queue_size := _} = ice_config:get(limits),
    ok = ice_stats:source_up(Mount, Props),
    ok = ice_stats:source_ip(Mount, source_ip(Source)),
    erlang:monitor(process, Source),
    {ok, #state{mount = Mount, source = Source, burst_size = Burst,
                title = maps:get(<<"title">>, Props, <<>>)}}.

handle_call(ping, _From, State) -> {reply, pong, State};
handle_call(title, _From, State) -> {reply, State#state.title, State};
handle_call(listener_count, _From, State) -> {reply, map_size(State#state.subscribers), State};
handle_call(listeners, _From, State) ->
    {reply, lists:sort([{Id, P} || {P, {Id, _}} <- maps:to_list(State#state.subscribers)]), State};
handle_call({subscribe, Pid}, _From, State) ->
    case full(State) of
        true ->
            {reply, {error, full}, State};
        false ->
            {Subs, Id} = case maps:take(Pid, State#state.subscribers) of
                {_, _} ->
                    {maps:get(Pid, State#state.subscribers), element(1, maps:get(Pid, State#state.subscribers))};
                error ->
                    Id0 = State#state.next_id,
                    Ref0 = monitor(process, Pid),
                    Entry = {Id0, Ref0},
                    Subs0 = maps:put(Pid, Entry, State#state.subscribers),
                    {Subs0, Id0}
            end,
            State1 = State#state{subscribers = Subs, next_id = max(State#state.next_id, Id + 1)},
            ok = ice_stats:bump({listeners, State#state.mount}),
            ok = ice_stats:bump(listener_connections),
            {reply, {ok, Id, burst(State1), source_props(State#state.mount)}, State1}
    end;
handle_call(_Request, _From, State) ->
    {reply, ok, State}.

handle_cast({audio, Bytes}, State) ->
    M = State#state.mount,
    ok = ice_stats:bump({bytes_read, M}, byte_size(Bytes)),
    lists:foreach(fun(P) -> P ! {audio, Bytes} end, maps:keys(State#state.subscribers)),
    {noreply, ring_push(Bytes, State)};
handle_cast({title, Title}, State) ->
    ok = ice_stats:source_set(State#state.mount, <<"title">>, Title),
    lists:foreach(fun(P) -> P ! {title, Title} end, maps:keys(State#state.subscribers)),
    {noreply, State#state{title = Title}};
handle_cast({unsubscribe, Pid}, State) ->
    {noreply, drop(Pid, State)};
handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info({'DOWN', Ref, process, Pid, _}, #state{subscribers = Subs} = State)
  when is_map_key(Pid, Subs) ->
    case maps:get(Pid, Subs) of
        {_, Ref} -> {noreply, drop(Pid, State)};
        _ -> {noreply, State}
    end;
handle_info({'DOWN', _, process, Source, _}, #state{source = Source} = State) ->
    %% The source process died: the mount goes away with it.
    {stop, shutdown, State};
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, #state{mount = M, subscribers = Subs}) ->
    lists:foreach(fun(P) -> P ! {mount_down, M} end, maps:keys(Subs)),
    ice_mount_registry:unregister(M),
    ice_stats:source_down(M),
    ok.

%% ------------------------------------------------------------------

full(State) ->
    case ice_config:mount(State#state.mount) of
        {ok, #{max_listeners := N}} when is_integer(N), N > 0 ->
            map_size(State#state.subscribers) >= N;
        {ok, #{max_listeners := N}} ->
            case catch list_to_integer(N) of
                Max when is_integer(Max), Max > 0 -> map_size(State#state.subscribers) >= Max;
                _ -> false
            end;
        _ ->
            false
    end.

drop(Pid, #state{subscribers = Subs} = State) ->
    case maps:take(Pid, Subs) of
        {_, Rest} ->
            ok = ice_stats:bump({listeners, State#state.mount}, -1),
            demonitor(element(2, maps:get(Pid, Subs)), [flush]),
            State#state{subscribers = Rest};
        error ->
            State
    end.

ring_push(Bytes, #state{ring = Ring, ring_bytes = Total, burst_size = Max} = State) ->
    evict(queue:in(Bytes, Ring), Total + byte_size(Bytes), Max, State).

evict(Ring, Total, Max, State) when Total > Max ->
    {{value, Old}, Ring1} = queue:out(Ring),
    evict(Ring1, Total - byte_size(Old), Max, State);
evict(Ring, Total, _Max, State) ->
    State#state{ring = Ring, ring_bytes = Total}.

burst(#state{ring = Ring}) ->
    iolist_to_binary(queue:to_list(Ring)).

source_props(Mount) ->
    case ets:lookup(ice_stats, Mount) of
        [{source, _, Props}] -> Props;
        [] -> #{}
    end.

%% The source's IP is recorded by ice_source; until then, unknown.
source_ip(_Source) -> <<>>.
