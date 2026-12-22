%%%-------------------------------------------------------------------
%% @doc Cluster registry (extension): the mounts whose home is another
%% node, and the <mount> settings they carried with them.
%%
%% ice_mounts_remote holds {Name, Pid} for peer mounts, filled from
%% {mount_up, ...} / {mount_down, ...} the peers' ice_cluster forwards
%% here, and emptied by the remote pid's DOWN when a node is lost.
%% ice_mount_settings holds the settings a mount announced with; a row
%% outlives the pid only for a grace period, so a deleted mount's
%% settings do not leak, yet a listener falling back after the home node
%% is lost still finds them.
%% @end
%%%-------------------------------------------------------------------
-module(ice_cluster_registry).

-behaviour(gen_server).

-export([start_link/0, whereis/1, remote_mounts/0, settings/1, apply/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(SERVER, ?MODULE).
-define(REMOTE, ice_mounts_remote).
-define(SETTINGS, ice_mount_settings).
-define(SETTINGS_GRACE_MS, 300000).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?SERVER}, ?MODULE, [], []).

%% A peer's pid serving Mount, if this node knows one.
-spec whereis(binary()) -> pid() | undefined.
whereis(Mount) ->
    case ets:info(?REMOTE) of
        undefined -> undefined;
        _ -> case ets:lookup(?REMOTE, Mount) of
                 [{_, Pid}] -> Pid;
                 [] -> undefined
             end
    end.

%% Mounts whose home is a peer: [{Name, Pid}].
-spec remote_mounts() -> [{binary(), pid()}].
remote_mounts() ->
    case ets:info(?REMOTE) of
        undefined -> [];
        _ -> ets:tab2list(?REMOTE)
    end.

%% The settings a mount carried here from its home node.
-spec settings(binary()) -> {ok, #{atom() => term()}} | default.
settings(Mount) ->
    case ets:info(?SETTINGS) of
        undefined -> default;
        _ -> case ets:lookup(?SETTINGS, Mount) of
                 [{_, S}] when is_map(S), map_size(S) > 0 -> {ok, S};
                 _ -> default
             end
    end.

%% Apply a message ice_cluster forwarded from a peer: a mount_up or a
%% mount_down. Runs in the registry so the tables change in one process.
-spec apply({mount_up, binary(), pid(), term(), map()} | {mount_down, binary(), pid()}) -> ok.
apply(Msg) ->
    gen_server:cast(?SERVER, Msg).

%% ------------------------------------------------------------------

init([]) ->
    case ets:info(?REMOTE) of
        undefined -> ets:new(?REMOTE, [named_table, public, set, {read_concurrency, true}, {heir, heir(), none}]);
        _ -> ets:delete_all_objects(?REMOTE)
    end,
    case ets:info(?SETTINGS) of
        undefined -> ets:new(?SETTINGS, [named_table, public, set, {read_concurrency, true}, {heir, heir(), none}]);
        _ -> ets:delete_all_objects(?SETTINGS)
    end,
    {ok, #{remote => #{}, expiring => #{}}}.

handle_call(_Request, _From, State) ->
    {reply, ok, State}.

handle_cast({mount_up, Mount, Pid, Props, Settings}, #{remote := Remote, expiring := Expiring} = State)
  when node(Pid) =/= node() ->
    %% A mount that moved nodes replaces its older pid here; that older
    %% pid's monitor is dropped so its DOWN cannot remove the new entry.
    _ = case maps:find(Mount, Remote) of
            {ok, {_, R, _}} -> erlang:demonitor(R, [flush]);
            error -> ok
        end,
    Ref = erlang:monitor(process, Pid),
    ets:insert(?REMOTE, {Mount, Pid}),
    ets:insert(?SETTINGS, {Mount, Settings}),
    ok = ice_stats:apply_source(Mount, [], Props),
    %% A fresh announcement cancels a pending expiry: the settings stay
    %% while the mount lives, however many times it went away before.
    {noreply, State#{remote := Remote#{Mount => {Pid, Ref, Settings}},
                     expiring := maps:remove(Mount, Expiring)}};
handle_cast({mount_down, Mount, Pid}, #{remote := Remote, expiring := Expiring} = State) ->
    %% Only the mount's own node may retract it; a stale message from a
    %% previous incarnation of the name must not drop a live one.
    case maps:find(Mount, Remote) of
        {ok, {Pid, Ref, _}} ->
            ets:delete(?REMOTE, Mount),
            erlang:demonitor(Ref, [flush]),
            ok = ice_stats:source_down(Mount),
            %% The settings stay for the grace period: a listener on this
            %% node may be resolving the fallback of this very mount.
            {noreply, State#{remote := maps:remove(Mount, Remote),
                             expiring := expire_later(Mount, Expiring)}};
        _ ->
            {noreply, State}
    end;
handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info({'DOWN', Ref, process, Pid, _}, #{remote := Remote, expiring := Expiring} = State) ->
    Lost = [M || {M, {P, R, _}} <- maps:to_list(Remote), P =:= Pid, R =:= Ref],
    lists:foreach(fun(M) ->
                          ets:delete(?REMOTE, M),
                          ok = ice_stats:source_down(M)
                  end, Lost),
    Expiring1 = lists:foldl(fun(M, Acc) -> expire_later(M, Acc) end, Expiring, Lost),
    {noreply, State#{remote := maps:without(Lost, Remote), expiring := Expiring1}};
handle_info({expire_settings, Mount, Token}, #{expiring := Expiring} = State) ->
    case maps:find(Mount, Expiring) of
        {ok, Token} ->
            ets:delete(?SETTINGS, Mount),
            {noreply, State#{expiring := maps:remove(Mount, Expiring)}};
        _ ->
            {noreply, State}
    end;
handle_info(_Info, State) ->
    {noreply, State}.

%% Schedule the settings row of a mount that is gone to be dropped after
%% a grace period. The token makes the timer a no-op if the mount is
%% announced again first.
expire_later(Mount, Expiring) ->
    Token = make_ref(),
    erlang:send_after(grace_ms(), self(), {expire_settings, Mount, Token}),
    Expiring#{Mount => Token}.

grace_ms() ->
    application:get_env(ice_ext, settings_grace_ms, ?SETTINGS_GRACE_MS).

terminate(_Reason, _State) ->
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.

%% The registered table heir; this process if it is not running yet.
heir() ->
    case ice_hooks:table_heir() of undefined -> self(); H -> H end.
