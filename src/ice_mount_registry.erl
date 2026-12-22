%%%-------------------------------------------------------------------
%% @doc Registry for live mounts: name -> pid. A tiny public ETS table so
%% every connection process can find a mount without a call.
%%
%% Cluster: a second table, ice_mounts_remote, holds the mounts whose home
%% is another node, filled from {mount_up, ...} / {mount_down, ...} the
%% peers' ice_cluster forward here, and emptied by the remote pid's DOWN
%% when a node is lost. whereis/1 reads both, local first.
%% @end
%%%-------------------------------------------------------------------
-module(ice_mount_registry).

-behaviour(gen_server).

%% This module's whereis/1 shadows the BIF; make every bare call the local one.
-compile({no_auto_import, [whereis/1]}).

-export([start_link/0, whereis/1, register/2, unregister/1, announce/3, retract/1, remote_mounts/0,
         local_mounts/0, settings/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(TABLE, ?MODULE).
-define(REMOTE, ice_mounts_remote).
%% A peer mount's <mount> settings, kept after its pid is gone: a listener
%% falling back needs them exactly then. A row outlives the mount only for
%% a grace period, so a deleted mount's settings do not leak forever.
-define(SETTINGS, ice_mount_settings).
-define(SETTINGS_GRACE_MS, 300000).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

%% The pid serving Mount, on this node or a peer's.
-spec whereis(binary()) -> pid() | undefined.
whereis(Mount) ->
    case ets:lookup(?TABLE, Mount) of
        [{_, Pid}] -> Pid;
        [] ->
            case ets:info(?REMOTE) of
                undefined -> undefined;
                _ -> case ets:lookup(?REMOTE, Mount) of
                         [{_, Pid}] -> Pid;
                         [] -> undefined
                     end
            end
    end.

-spec register(binary(), pid()) -> {ok, reference()} | {error, mount_in_use}.
register(Mount, Pid) ->
    gen_server:call(?MODULE, {register, Mount, Pid}).

-spec unregister(binary()) -> ok.
unregister(Mount) ->
    gen_server:cast(?MODULE, {unregister, Mount}).

%% Tell every peer that Mount (this process) is live with Props and the
%% mount's settings from this node's config. Called from the mount
%% process, so self() is the mount pid peers will talk to.
-spec announce(binary(), #{binary() => binary()}, #{atom() => term()}) -> ok.
announce(Mount, Props, Settings) ->
    lists:foreach(fun(P) -> P ! {mount_up, Mount, self(), Props, Settings} end, ice_cluster:peers()),
    ok.

%% Tell every peer that Mount is gone. Called from the mount's terminate.
-spec retract(binary()) -> ok.
retract(Mount) ->
    lists:foreach(fun(P) -> P ! {mount_down, Mount, self()} end, ice_cluster:peers()),
    ok.

%% Mounts whose home is a peer: [{Name, Pid}].
-spec remote_mounts() -> [{binary(), pid()}].
remote_mounts() ->
    case ets:info(?REMOTE) of
        undefined -> [];
        _ -> ets:tab2list(?REMOTE)
    end.

%% Mounts whose home is this node: [{Name, Pid}]. The only reader of the
%% local table outside this module, so its name stays private here.
-spec local_mounts() -> [{binary(), pid()}].
local_mounts() ->
    case ets:info(?TABLE) of
        undefined -> [];
        _ -> ets:tab2list(?TABLE)
    end.

%% The <mount> settings that apply to Mount on this node: this node's own
%% block when it has one, else the block the mount's home node sent with
%% its announcement. A mount's config travels with it, so a fallback or
%% limit written where the source connected holds on every node, and
%% still holds there when that node is lost.
-spec settings(binary()) -> {ok, #{atom() => term()}} | default.
settings(Mount) ->
    Own = ice_config:mount(Mount),
    %% A type="default" block answers every mount name, so it must not
    %% mask the settings a mount carried here from its home node: only a
    %% block for this mount, or the absence of any, decides.
    case Own of
        {ok, #{mount_type := default}} ->
            case remote_settings(Mount) of
                {ok, S} -> {ok, S};
                default -> Own
            end;
        {ok, _} ->
            Own;
        default ->
            case remote_settings(Mount) of
                {ok, S} -> {ok, S};
                default -> default
            end
    end.

remote_settings(Mount) ->
    case ets:info(?SETTINGS) of
        undefined -> default;
        _ -> case ets:lookup(?SETTINGS, Mount) of
                 [{_, S}] when is_map(S), map_size(S) > 0 -> {ok, S};
                 _ -> default
             end
    end.

%% ------------------------------------------------------------------

init([]) ->
    %% erlang:whereis/1: the process registry, not the mount table.
    Owner = case erlang:whereis(ice_sup) of undefined -> self(); Pid -> Pid end,
    case ets:info(?TABLE) of
        undefined -> ets:new(?TABLE, [named_table, public, set, {read_concurrency, true}, {heir, Owner, none}]);
        _ -> ok
    end,
    case ets:info(?REMOTE) of
        undefined -> ets:new(?REMOTE, [named_table, public, set, {read_concurrency, true}, {heir, Owner, none}]);
        _ -> ets:delete_all_objects(?REMOTE)
    end,
    case ets:info(?SETTINGS) of
        undefined -> ets:new(?SETTINGS, [named_table, public, set, {read_concurrency, true}, {heir, Owner, none}]);
        _ -> ets:delete_all_objects(?SETTINGS)
    end,
    {ok, #{local => #{}, remote => #{}, expiring => #{}}}.

handle_call({register, Mount, Pid}, _From, #{local := Local} = State) ->
    case whereis(Mount) of
        undefined ->
            Ref = erlang:monitor(process, Pid),
            ets:insert(?TABLE, {Mount, Pid}),
            {reply, {ok, Ref}, State#{local := Local#{Mount => Ref}}};
        _ ->
            {reply, {error, mount_in_use}, State}
    end;
handle_call(_Request, _From, State) ->
    {reply, ok, State}.

handle_cast({unregister, Mount}, #{local := Local} = State) ->
    ets:delete(?TABLE, Mount),
    {noreply, State#{local := maps:remove(Mount, Local)}};
handle_cast({mount_up, Mount, Pid, Props, Settings},
             #{remote := Remote, expiring := Expiring} = State)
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
    ok = ice_stats:source_remote(Mount, Props),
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
            ice_stats:source_remote_down(Mount),
            %% The settings stay for the grace period: a listener on this
            %% node may be resolving the fallback of this very mount.
            {noreply, State#{remote := maps:remove(Mount, Remote),
                             expiring := expire_later(Mount, Expiring)}};
        _ ->
            {noreply, State}
    end;
handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info({'DOWN', Ref, process, Pid, _},
            #{remote := Remote, expiring := Expiring} = State) ->
    Lost = [M || {M, {P, R, _}} <- maps:to_list(Remote), P =:= Pid, R =:= Ref],
    %% The settings stay: a listener on this node is about to resolve the
    %% fallback of exactly this mount, and the home node cannot tell it.
    lists:foreach(fun(M) ->
                          ets:delete(?REMOTE, M),
                          ice_stats:source_remote_down(M)
                  end, Lost),
    Expiring1 = lists:foldl(fun(M, Acc) -> expire_later(M, Acc) end, Expiring, Lost),
    {noreply, State#{remote := maps:without(Lost, Remote), expiring := Expiring1}};
handle_info({expire_settings, Mount, Token}, #{expiring := Expiring} = State) ->
    case maps:find(Mount, Expiring) of
        {ok, Token} ->
            %% Nothing re-announced it since: drop the row so a mount that
            %% no longer exists anywhere does not keep its settings forever.
            ets:delete(?SETTINGS, Mount),
            {noreply, State#{expiring := maps:remove(Mount, Expiring)}};
        _ ->
            {noreply, State}
    end;
handle_info({'DOWN', Ref, process, _, _}, #{local := Local} = State) ->
    Mounts = [M || {M, R} <- maps:to_list(Local), R =:= Ref],
    lists:foreach(fun(M) -> ets:delete(?TABLE, M) end, Mounts),
    {noreply, State#{local := maps:without(Mounts, Local)}};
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
    application:get_env(ice, settings_grace_ms, ?SETTINGS_GRACE_MS).

terminate(_Reason, _State) ->
    ok.

code_change(_OldVsn, State, _Extra) ->
    {ok, State}.
