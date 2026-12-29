%%%-------------------------------------------------------------------
%% @doc One process per live mount. Owns the ring buffer used for
%% burst-on-connect, the subscriber set, and the source's identity.
%% Subscribers receive {audio, Bytes}, {title, Title} and {mount_down, M}.
%% @end
%%%-------------------------------------------------------------------
-module(ice_mount).

-behaviour(gen_server).

-export([start_link/4, attach/3, attach/4, detach/1, push/2, subscribe/2, subscribe/5, unsubscribe/2,
         listeners/1, listener_count/1, set_title/2, title/1, whereis_mount/1, ping/1,
         set_fallback/2, move_listeners/2, kill_listener/2, fallback/1, override_back/1, code_change/3]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-define(TABLE, ice_mounts).

-record(state, {
    mount :: binary(),
    source :: pid(),
    ring = queue:new() :: queue:queue(binary()),
    ring_bytes = 0 :: non_neg_integer(),
    burst_size :: pos_integer(),
    %% subscriber pid => {Id, MonitorRef, Since, Peer, Agent}
    subscribers = #{} :: #{pid() => {Id :: pos_integer(), reference(), erlang:monotonic_time(),
                                      binary(), binary()}},
    next_id = 1 :: pos_integer(),
    title = <<>> :: binary(),
    fallback = undefined :: binary() | undefined,
    dump :: file:fd() | undefined
}).

-define(DUMP_CHUNK, 65536).

%% ------------------------------------------------------------------
%% Lifecycle
%% ------------------------------------------------------------------

%% Called by ice_mount_sup. Registers as ice_mount_<name>.
-spec start_link(binary(), pid(), #{binary() => binary()}, client | relay) -> {ok, pid()} | {error, term()}.
start_link(Mount, Source, Props, Kind) ->
    gen_server:start_link(?MODULE, [Mount, Source, Props, Kind], []).

%% Attach a source to Mount. Fails if a source is already attached.
-spec attach(binary(), pid(), #{binary() => binary()}) -> {ok, pid()} | {error, mount_in_use | term()}.
attach(Mount, Source, Props) ->
    attach(Mount, Source, Props, client).

-spec attach(binary(), pid(), #{binary() => binary()}, client | relay) -> {ok, pid()} | {error, term()}.
attach(Mount, Source, Props, Kind) ->
    case not ice_hooks:admit_source() orelse source_limit_reached(Mount) of
        true ->
            %% Icecast: "too many sources connected", a 403. Counted before
            %% the name is checked so a refused source never starts a mount.
            ice_log:warning("source: ~ts refused, source limit reached", [Mount]),
            {error, source_limit};
        false ->
            attach_existing(Mount, Source, Props, Kind)
    end.

%% <sources> caps the mounts this node serves. A mount being re-attached
%% under a name that is already live (a takeover) does not count twice.
source_limit_reached(Mount) ->
    #{sources := Max} = ice_config:get(limits),
    Live = length(ice_mount_registry:local_mounts()) + ice_ext_sources(),
    Live >= Max andalso whereis_mount(Mount) =:= undefined.

%% Mounts whose home is elsewhere, for the limit. The core counts its
%% own; an extension may add to the count through this hook, and with no
%% extension the answer is zero.
ice_ext_sources() ->
    ice_hooks:remote_mount_count().

attach_existing(Mount, Source, Props, Kind) ->
    case whereis_mount(Mount) of
        Existing when is_pid(Existing), node(Existing) =/= node() ->
            %% Live on a peer: the name is taken cluster-wide, and a
            %% distributed call to ask whether it is a file would only
            %% ever answer no (a fallback file is never a remote mount).
            {error, mount_in_use};
        Existing when is_pid(Existing) ->
            %% A fallback file streams under the mount's own name; a real
            %% source with fallback-override takes the mount over. A mount
            %% that was just killed can still be in the registry for the
            %% moment before its monitor drops it: its call exits noproc,
            %% and the name is ours.
            case call(Existing, is_file_source, dead) of
                true ->
                    ice_log:info("mount: ~ts taken over from its fallback file", [Mount]),
                    %% Listeners stay: they re-attach to the new source below.
                    gen_server:call(Existing, {resume_listeners, Mount}),
                    gen_server:stop(Existing, shutdown, infinity),
                    attach(Mount, Source, Props, Kind);
                dead ->
                    start_new(Mount, Source, Props, Kind);
                _ ->
                    {error, mount_in_use}
            end;
        undefined ->
            start_new(Mount, Source, Props, Kind);
        _ ->
            {error, mount_in_use}
    end.

%% Supervisor-start a fresh mount and register it under Mount.
start_new(Mount, Source, Props, Kind) ->
    case supervisor:start_child(ice_mount_sup, [Mount, Source, Props, Kind]) of
        {ok, Pid} ->
            case ice_mount_registry:register(Mount, Pid) of
                {ok, _} -> {ok, Pid};
                {error, _} -> gen_server:stop(Pid, shutdown, infinity), {error, mount_in_use}
            end;
        Error ->
            {error, Error}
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

%% ok when the title was handed to the mount, {error, no_mount} when there is
%% no such mount. The Shoutcast metadata route answers 400 on the latter, as
%% admin.c does: a title for a mount that is not on air is not a success.
-spec set_title(binary(), binary()) -> ok | {error, no_mount}.
set_title(Mount, Title) ->
    case whereis_mount(Mount) of
        undefined -> {error, no_mount};
        Pid -> gen_server:cast(Pid, {title, Title}), ok
    end.

-spec title(binary()) -> binary().
title(Mount) ->
    case whereis_mount(Mount) of
        undefined -> <<>>;
        Pid -> call(Pid, title, <<>>)
    end.

%% ------------------------------------------------------------------
%% Listener side
%% ------------------------------------------------------------------

%% Subscribe Pid. Returns the burst (ring contents) and the mount's stats
%% props. Refuses with full at max_listeners.
-spec subscribe(binary(), pid()) -> {ok, Id :: pos_integer(), Burst :: binary(), Props :: map()} |
                                    {error, full | no_mount}.
subscribe(Mount, Pid) ->
    subscribe(Mount, Pid, <<>>, <<>>, <<>>).

%% Peer is the listener's address and Agent its user-agent as sent, kept
%% for /admin/listclients. NodeName is the listener's node.
-spec subscribe(binary(), pid(), binary(), binary(), binary()) ->
          {ok, Id :: pos_integer(), Burst :: binary(), Props :: map()} | {error, full | no_mount}.
subscribe(Mount, Pid, Peer, Agent, NodeName) ->
    case whereis_mount(Mount) of
        undefined -> {error, no_mount};
        MountPid -> gen_server:call(MountPid, {subscribe, Pid, Peer, Agent, NodeName})
    end.

-spec unsubscribe(binary(), pid()) -> ok.
unsubscribe(Mount, Pid) ->
    case whereis_mount(Mount) of
        undefined -> ok;
        P -> gen_server:cast(P, {unsubscribe, Pid})
    end.

%% {Id, Pid, ConnectedSeconds} for admin listclients.
-spec listeners(binary()) -> [{pos_integer(), pid(), non_neg_integer()}].
listeners(Mount) ->
    case whereis_mount(Mount) of
        undefined -> [];
        Pid -> gen_server:call(Pid, listeners)
    end.

%% The runtime fallback (/admin/fallbacks), or undefined when only configured.
-spec fallback(binary()) -> binary() | undefined.
fallback(Mount) ->
    case whereis_mount(Mount) of
        undefined -> undefined;
        Pid ->
            %% A mount that was killed can still be in the registry for
            %% the moment before its monitor drops it; a call to it then
            %% exits, which must not take the resolver down with it.
            call(Pid, fallback, undefined)
    end.

%% Called by ice_fallback:override when this mount's fallbacks hold listeners.
override_back(_Mount) -> ok.

%% Set the fallback mount at runtime (/admin/fallbacks).
-spec set_fallback(binary(), binary()) -> ok.
set_fallback(Mount, Fallback) ->
    case whereis_mount(Mount) of
        undefined -> ok;
        Pid -> gen_server:cast(Pid, {set_fallback, Fallback}), ok
    end.

%% Move every listener to Dest (/admin/moveclients).
-spec move_listeners(binary(), binary()) -> ok.
move_listeners(Mount, Dest) ->
    case whereis_mount(Mount) of
        undefined -> ok;
        Pid -> gen_server:cast(Pid, {move_listeners, Dest}), ok
    end.

%% Disconnect one listener by id (/admin/killclient).
-spec kill_listener(binary(), binary() | pos_integer()) -> ok | error.
kill_listener(Mount, Id) ->
    case whereis_mount(Mount) of
        undefined -> error;
        Pid -> gen_server:call(Pid, {kill_listener, Id})
    end.

-spec listener_count(binary()) -> non_neg_integer().
listener_count(Mount) ->
    case whereis_mount(Mount) of
        undefined -> 0;
        Pid -> call(Pid, listener_count, 0)
    end.

%% A call to a mount whose pid a kill left stale in the registry for a
%% moment exits instead of answering; callers that only read an answer
%% get Default rather than a crash.
call(Pid, Request, Default) ->
    try gen_server:call(Pid, Request)
    catch exit:_ -> Default end.

%% ------------------------------------------------------------------

init([Mount, Source, Props0, Kind]) ->
    process_flag(trap_exit, true),
    %% Marks this process as the mount for ice_fallback:target/1.
    put(ice_mount_self, Mount),
    Props = apply_mount_overrides(Mount, Props0),
    #{burst_size := Burst} = ice_config:get(limits),
    ok = ice_stats:source_up(Mount, Props, Kind),
    %% <hidden>: off the public pages, still streaming. The rule lives with
    %% the stats, shared with the path that replicates a mount from a peer.
    ok = ice_stats:mark_hidden(Mount),
    ice_hooks:mount_up(Mount, self(), Props, portable_settings(Mount)),
    Dump = open_dump(Mount),
    erlang:monitor(process, Source),
    ice_auth:mount_event(add, Mount),
    ice_fallback:override(Mount),
    ice_yp:mount_up(Mount),
    run_hook(Mount, on_connect),
    {ok, #state{mount = Mount, source = Source, burst_size = Burst,
                title = maps:get(<<"title">>, Props, <<>>), dump = Dump}}.

handle_call(ping, _From, State) -> {reply, pong, State};
handle_call(title, _From, State) -> {reply, State#state.title, State};
handle_call(listener_count, _From, State) -> {reply, map_size(State#state.subscribers), State};
%% {Id, Peer, Agent, ConnectedSeconds} for admin listclients, in id order.
handle_call(listeners, _From, State) ->
    Now = erlang:monotonic_time(),
    Rows = [{Id, Peer, Agent, (Now - Since) div 1000000000}
            || {_P, {Id, _, Since, Peer, Agent}} <- maps:to_list(State#state.subscribers)],
    {reply, lists:sort(Rows), State};
handle_call(fallback, _From, State) ->
    {reply, State#state.fallback, State};
handle_call(settings, _From, State) ->
    {reply, portable_settings(State#state.mount), State};
handle_call({resume_listeners, Same}, _From, State) ->
    %% fallback-override takeover: listeners re-attach to the same name
    %% once the new source's mount is up.
    lists:foreach(fun(P) -> P ! {mount_resume, Same} end, maps:keys(State#state.subscribers)),
    {reply, ok, State#state{subscribers = #{}}};
handle_call(is_file_source, _From, State) ->
    {reply, maps:get(<<"user_agent">>, source_props(State#state.mount), <<>>) =:= <<"Fallback">>, State};
handle_call({kill_listener, Id}, _From, State) ->
    case [{P, Ref} || {P, {I, Ref, _, _, _}} <- maps:to_list(State#state.subscribers), I =:= to_int(Id)] of
        [{P, _} | _] ->
            P ! {kick, State#state.mount},
            {reply, ok, drop(P, State)};
        [] ->
            {reply, error, State}
    end;
handle_call({subscribe, Pid, Peer, Agent, _NodeName}, _From, State) ->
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
                    Entry = {Id0, Ref0, erlang:monotonic_time(), Peer, Agent},
                    Subs0 = maps:put(Pid, Entry, State#state.subscribers),
                    {Subs0, Id0}
            end,
            State1 = State#state{subscribers = Subs, next_id = max(State#state.next_id, Id + 1)},
            ok = ice_stats:bump({listeners, State#state.mount}),
            ok = ice_stats:bump(listeners),
            ice_hooks:stats_changed(State#state.mount, [listeners, listener_connections]),
            {reply, {ok, Id, burst(State1), source_props(State#state.mount)}, State1}
    end;
handle_call(_Request, _From, State) ->
    {reply, ok, State}.

handle_cast({audio, Bytes}, State) ->
    M = State#state.mount,
    dump_write(State#state.dump, Bytes),
    %% Ring first: a listener that subscribes after seeing bytes_read
    %% increment must find those bytes in the burst.
    State1 = ring_push(Bytes, State),
    lists:foreach(fun(P) -> P ! {audio, Bytes} end, maps:keys(State#state.subscribers)),
    ok = ice_stats:bump({bytes_read, M}, byte_size(Bytes)),
    ice_hooks:stats_changed(M, [bytes_read]),
    {noreply, State1};
handle_cast({title, Title}, State) ->
    ok = ice_stats:source_set(State#state.mount, <<"title">>, Title),
    lists:foreach(fun(P) -> P ! {title, Title} end, maps:keys(State#state.subscribers)),
    ice_yp:title_changed(State#state.mount),
    %% playlistlog: "CLF-date|mount|listeners|metadata", as logging.c writes it.
    ice_log:playlist("~s|~ts|~B|~ts", [clf_time(), State#state.mount,
                                        map_size(State#state.subscribers), Title]),
    ice_hooks:stats_changed(State#state.mount, [title]),
    {noreply, State#state{title = Title}};
handle_cast({unsubscribe, Pid}, State) ->
    {noreply, drop(Pid, State)};
handle_cast({stats_bump, Key, N}, State) ->
    %% A listener on another node counts here: this node owns the counters.
    ok = ice_stats:bump({Key, State#state.mount}, N),
    ice_hooks:stats_changed(State#state.mount, [Key]),
    {noreply, State};
handle_cast({set_fallback, Fallback}, State) ->
    {noreply, State#state{fallback = Fallback}};
handle_cast({move_listeners, Dest}, State) ->
    lists:foreach(fun(P) -> P ! {move, Dest} end, maps:keys(State#state.subscribers)),
    {noreply, State};
handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info({'DOWN', Ref, process, Pid, _}, #state{subscribers = Subs} = State)
  when is_map_key(Pid, Subs) ->
    case maps:get(Pid, Subs) of
        {_, Ref, _, _, _} -> {noreply, drop(Pid, State)};
        _ -> {noreply, State}
    end;
handle_info({'DOWN', _, process, Source, _}, #state{source = Source} = State) ->
    %% The source process died: the mount goes away with it.
    {stop, shutdown, State};
handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, #state{mount = M, source = Source, subscribers = Subs, fallback = FB, dump = Dump}) ->
    close_dump(Dump),
    %% The mount is the source's owner on the wire: when the mount stops
    %% (killsource, a takeover), the source connection closes with it, as
    %% Icecast's command_kill_source destroys the source client. The
    %% source is only monitored, so it would otherwise keep streaming
    %% into a mount that no longer exists. A source that is already gone
    %% (it caused this terminate) is skipped.
    case is_process_alive(Source) of
        true -> exit(Source, shutdown);
        false -> ok
    end,
    Dest = case ice_fallback:resolve(M, FB, [M]) of
        {mount, D} -> D;
        _ -> none
    end,
    ice_log:info("mount: ~ts down (~p); ~B listener(s) -> ~p", [M, _Reason, map_size(Subs), Dest]),
    lists:foreach(fun(P) -> P ! {mount_fallback, M, Dest} end, maps:keys(Subs)),
    ice_mount_registry:unregister(M),
    ice_hooks:mount_down(M, self()),
    ice_auth:mount_event(remove, M),
    ice_yp:mount_down(M),
    run_hook(M, on_disconnect),
    ice_stats:source_down(M),
    ok.

%% The docs: stream-name, stream-description, stream-url, genre, bitrate,
%% type and subtype in a <mount> block override what the source sent.
apply_mount_overrides(Mount, Props) ->
    case ice_config:mount(Mount) of
        {ok, M} ->
            maps:fold(fun(K, V, Acc) ->
                              case override_key(K) of
                                  undefined -> Acc;
                                  Stat when is_list(V) -> Acc#{Stat => unicode:characters_to_binary(V)};
                                  _ -> Acc
                              end
                      end, Props, M);
        _ ->
            Props
    end.

%% The <mount> settings that travel with the mount to the peers. Whatever
%% is a credential or names a node-local authenticator stays home: a
%% peer never sees a password, and could not use a path or URL to one of
%% our files or services anyway.
portable_settings(Mount) ->
    case ice_config:mount(Mount) of
        {ok, M} -> maps:without([password, username, authentication, 'authentication',
                                 mount_type, mount_name], M);
        default -> #{}
    end.

override_key(stream_name) -> <<"ice-name">>;
override_key(stream_description) -> <<"ice-description">>;
override_key(stream_url) -> <<"ice-url">>;
override_key(genre) -> <<"ice-genre">>;
override_key(bitrate) -> <<"ice-bitrate">>;
override_key(type) -> <<"content-type">>;
override_key(subtype) -> <<"ice-subtype">>;
override_key(_) -> undefined.

%% <dump-file>: a file receiving every byte the source sends, opened on
%% attach. strftime(3) patterns in the name are expanded once.
open_dump(Mount) ->
    case ice_config:mount(Mount) of
        {ok, #{dump_file := Name}} ->
            Path = strftime(Name),
            filelib:ensure_dir(Path),
            case file:open(Path, [write, raw, append]) of
                {ok, Fd} -> Fd;
                {error, Reason} ->
                    ice_log:warning("dump: cannot open ~ts: ~p", [Path, Reason]),
                    undefined
            end;
        _ ->
            undefined
    end.

close_dump(undefined) -> ok;
close_dump(Fd) -> try file:close(Fd) catch _:_ -> ok end.

dump_write(undefined, _Bytes) -> ok;
dump_write(Fd, Bytes) -> file:write(Fd, Bytes).

%% The strftime patterns the docs name (%F) plus the common ones.
strftime(Name) ->
    {{Y, Mo, D}, {H, Mi, S}} = calendar:local_time(),
    Vars = [{"%F", "~4..0B-~2..0B-~2..0B", [Y, Mo, D]},
            {"%Y", "~4..0B", [Y]}, {"%m", "~2..0B", [Mo]}, {"%d", "~2..0B", [D]},
            {"%H", "~2..0B", [H]}, {"%M", "~2..0B", [Mi]}, {"%S", "~2..0B", [S]}],
    lists:foldl(fun({Pat, Fmt, Args}, Acc) ->
                        binary:replace(Acc, list_to_binary(Pat),
                                       list_to_binary(io_lib:format(Fmt, Args)), [global])
                end, unicode:characters_to_binary(Name), Vars).

%% CLF time, the format logging.h's LOGGING_FORMAT_CLF uses:
%% %d/%b/%Y:%H:%M:%S %z
clf_time() ->
    {{Y, Mo, D}, {H, Mi, S}} = calendar:local_time(),
    Offset = utc_offset(),
    Sign = case Offset >= 0 of true -> $+; false -> $- end,
    Mins = abs(Offset) div 60,
    lists:flatten(io_lib:format("~2..0B/~s/~4..0B:~2..0B:~2..0B:~2..0B ~c~2..0B~2..0B",
                                [D, month(Mo), Y, H, Mi, S, Sign, Mins div 60, Mins rem 60])).

month(1) -> "Jan"; month(2) -> "Feb"; month(3) -> "Mar"; month(4) -> "Apr";
month(5) -> "May"; month(6) -> "Jun"; month(7) -> "Jul"; month(8) -> "Aug";
month(9) -> "Sep"; month(10) -> "Oct"; month(11) -> "Nov"; month(12) -> "Dec".

utc_offset() ->
    Local = calendar:datetime_to_gregorian_seconds(calendar:local_time()),
    Utc = calendar:datetime_to_gregorian_seconds(calendar:universal_time()),
    (Local - Utc) div 60.

%% on-connect / on-disconnect: a program run with the mount name as its
%% argument. The stream does not wait for it, and its output is dropped.
run_hook(Mount, Which) ->
    case ice_config:mount(Mount) of
        {ok, M} when is_map_key(Which, M) ->
            Cmd = unicode:characters_to_list(maps:get(Which, M)),
            Arg = unicode:characters_to_list(Mount),
            try open_port({spawn, Cmd ++ " " ++ Arg}, [stderr_to_stdout, {line, 256}]) of
                Port ->
                    spawn(fun() -> drain(Port) end),
                    ok
            catch
                Class:Reason ->
                    ice_log:warning("hook ~p on ~ts failed to start: ~p:~p", [Which, Mount, Class, Reason])
            end;
        _ ->
            ok
    end.

drain(Port) ->
    receive
        {Port, {data, _}} -> drain(Port);
        {Port, {exit_status, _}} -> port_close(Port);
        {Port, closed} -> ok
    after 60000 ->
        try port_close(Port) catch _:_ -> ok end
    end.

%% ------------------------------------------------------------------

full(State) ->
    case ice_config:mount(State#state.mount) of
        {ok, #{max_listeners := N}} ->
            Max = to_int(N),
            Max > 0 andalso map_size(State#state.subscribers) >= Max;
        _ ->
            false
    end.

to_int(N) when is_integer(N) -> N;
to_int(S) -> case string:to_integer(S) of {I, _} -> I; _ -> 0 end.

drop(Pid, #state{subscribers = Subs} = State) ->
    case maps:take(Pid, Subs) of
        {_, Rest} ->
            ok = ice_stats:bump({listeners, State#state.mount}, -1),
            ok = ice_stats:bump(listeners, -1),
            demonitor(element(2, maps:get(Pid, Subs)), [flush]),
            ice_hooks:stats_changed(State#state.mount, [listeners]),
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

%%% Identity: no record state changed in this release.
-spec code_change(term(), term(), term()) -> {ok, term()}.
code_change(_OldVsn, State, _Extra) -> {ok, State}.
