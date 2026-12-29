%%%-------------------------------------------------------------------
%% @doc The one extension point of the Icecast core.
%%
%% The core implements Icecast 2.4.4 and nothing else. A station-only
%% feature lives in another application and registers a handler module
%% here for the hooks it cares about; every hook has a core default that
%% is the Icecast behaviour, so the core is complete with no handler at
%% all. Handlers are applied in registration order; a hook that produces
%% a value uses the first handler's answer that differs from the default
%% input, so a handler that has nothing to say returns `default`.
%%
%% Handlers are plain modules and must export exactly the hooks they
%% register for, with these arities:
%%
%%   admit_listener/0         -> boolean()   admission of a new listener socket
%%   admit_source/0           -> boolean()   admission of a new source
%%   config_elements/0        -> [{ElementName, ParseFun}] where
%%                                ParseFun(#xmlElement{}) -> term()
%%   mount_up/4               (Mount, Pid, Props, Settings) -> ok
%%   mount_down/2             (Mount, Pid) -> ok
%%   whereis_mount/2          (Mount, LocalPid | undefined) -> Pid | undefined | default
%%   mount_settings/2         (Mount, OwnSettings) -> {ok, Map} | default | default
%%   listener_bump/4          (Mount, MountPid, Key, N) -> ok
%%   mount_lost/2             (Mount, Dest) -> Dest' | none | default
%%   stats_changed/2          (Mount, Changed) -> ok   where Changed is a
%%                            list of the counter keys that moved
%%   config_loaded/0          () -> ok   a new config is in force; an
%%                            extension resets whatever it parsed and
%%                            re-reads it (the hook modules named by the
%%                            loaded applications are asked, as for
%%                            config_elements/0, since this runs during
%%                            the core's start before they are registered)
%%
%% The `default' atom means "no opinion; next handler, then the core".
%% @end
%%%-------------------------------------------------------------------
-module(ice_hooks).

-export([admit_listener/0, admit_source/0, register/2, handlers/1, config_elements/0, config_loaded/0, mount_up/4, mount_down/2,
         whereis_mount/2, mount_settings/2, listener_bump/4, mount_lost/2, stats_changed/2,
         remote_mount_count/0, table_heir/0]).
-export([init/0, stop/0, start_heir/0]).

-define(TABLE, ice_hooks).

%% Register Module for the hooks in Hooks (a list of hook names as atoms,
%% e.g. [mount_up, mount_down]). Idempotent per {hook, module}.
-spec register(module(), [atom()]) -> ok.
register(Module, Hooks) ->
    init(),
    [ets:insert(?TABLE, {{Hook, Module}, Module}) || Hook <- Hooks],
    ok.

%% The modules registered for Hook, in registration order.
-spec handlers(atom()) -> [module()].
handlers(Hook) ->
    case ets:info(?TABLE) of
        undefined -> [];
        _ -> [M || {{H, _}, M} <- ets:tab2list(?TABLE), H =:= Hook]
    end.

%% ------------------------------------------------------------------
%% The hooks, each with its core default.
%% ------------------------------------------------------------------

%% Config elements owned by extensions: [{Name, ParseFun}].
%%
%% The config is parsed before any extension process starts, so this
%% hook cannot be registered at runtime. Instead every loaded application
%% may name a hook module in its env under 'hooks'; those modules are
%% asked for their config elements here. The core still knows no
%% extension by name.
-spec config_elements() -> [{atom(), fun((term()) -> term())}].
config_elements() ->
    lists:append([M:config_elements() || M <- app_hook_modules()]
                 ++ [M:config_elements() || M <- handlers(config_elements)]).

%% A new config is in force. Asked of the application-named hook modules
%% (and any registered), so an extension can reset state from the previous
%% config even when the new one has none of its elements.
-spec config_loaded() -> ok.
config_loaded() ->
    [M:config_loaded() || M <- app_hook_modules() ++ handlers(config_loaded)],
    ok.

%% The hook modules named by loaded applications: {hooks, [Module]}.
app_hook_modules() ->
    lists:usort(lists:append([[M || M <- application:get_env(App, hooks, [])]
                              || {App, _, _} <- application:loaded_applications()])).

-spec mount_up(binary(), pid(), #{binary() => binary()}, #{atom() => term()}) -> ok.
mount_up(Mount, Pid, Props, Settings) ->
    [M:mount_up(Mount, Pid, Props, Settings) || M <- handlers(mount_up)],
    ok.

-spec mount_down(binary(), pid()) -> ok.
mount_down(Mount, Pid) ->
    [M:mount_down(Mount, Pid) || M <- handlers(mount_down)],
    ok.

-spec admit_listener() -> boolean().
admit_listener() ->
    lists:all(fun(M) -> M:admit_listener() end, handlers(admit_listener)).

-spec admit_source() -> boolean().
admit_source() ->
    lists:all(fun(M) -> M:admit_source() end, handlers(admit_source)).

%% The pid serving Mount. Local is what the core's own table holds.
-spec whereis_mount(binary(), pid() | undefined) -> pid() | undefined.
whereis_mount(Mount, Local) ->
    first_answer(Local, [fun() -> M:whereis_mount(Mount, Local) end || M <- handlers(whereis_mount)]).

%% The <mount> settings that apply on this node. Own is ice_config:mount/1's answer.
-spec mount_settings(binary(), {ok, map()} | default) -> {ok, map()} | default.
mount_settings(Mount, Own) ->
    first_answer(Own, [fun() -> M:mount_settings(Mount, Own) end || M <- handlers(mount_settings)]).

%% Count N for Key on Mount for a listener. The core bumps the local
%% counter; an extension may route the bump to the mount's home node.
-spec listener_bump(binary(), pid() | undefined, atom(), integer()) -> ok.
listener_bump(Mount, MountPid, Key, N) ->
    %% A mount on this node is counted here, through the core's own
    %% counter, and the change is reported. The handlers are asked only
    %% for a mount that is not local, so the common path costs what it
    %% did before any extension existed.
    case is_pid(MountPid) andalso node(MountPid) =/= node() of
        false ->
            ok = ice_stats:bump({Key, Mount}, N),
            stats_changed(Mount, [Key]);
        true ->
            case handlers(listener_bump) of
                [] -> ok = ice_stats:bump({Key, Mount}, N);
                [M | _] -> M:listener_bump(Mount, MountPid, Key, N)
            end
    end.

%% The mount a listener followed is gone. From is that mount; Dest is the
%% fallback its own node resolved to (none when it had none). The core
%% follows Dest, or finishes the listener when there is none.
-spec mount_lost(binary(), binary() | none) -> {mount, binary()} | none.
mount_lost(Mount, Dest) ->
    case first_answer(Dest, [fun() -> M:mount_lost(Mount, Dest) end || M <- handlers(mount_lost)]) of
        none -> none;
        D -> {mount, D}
    end.

%% How many mounts this node serves that the core's own table does not
%% hold, for the <sources> limit. The core answers zero; an extension
%% that knows of mounts elsewhere on this node's behalf adds to it.
-spec remote_mount_count() -> non_neg_integer().
remote_mount_count() ->
    lists:sum([M:remote_mount_count() || M <- handlers(remote_mount_count)]).

%% A mount's counters or props changed on this node. Changed names the
%% keys that moved (listeners, bytes_read, title, ...). The core only
%% keeps its own counters; an extension may mirror them elsewhere.
-spec stats_changed(binary(), [atom()]) -> ok.
stats_changed(Mount, Changed) ->
    [M:stats_changed(Mount, Changed) || M <- handlers(stats_changed)],
    ok.

%% ------------------------------------------------------------------

%% Ask each handler in order; the first answer that is not the atom
%% `default' wins, else the core's own answer.
first_answer(Default, []) -> Default;
first_answer(Default, [F | Rest]) ->
    case F() of
        default -> first_answer(Default, Rest);
        Answer -> Answer
    end.

init() ->
    case ets:info(?TABLE) of
        undefined ->
            Heir = case table_heir() of undefined -> self(); H -> H end,
            ets:new(?TABLE, [named_table, public, set, {read_concurrency, true}, {heir, Heir, none}]),
            ok;
        _ ->
            ok
    end.

%% A heir for a public ETS table whose owner may die before the
%% application stops. A supervisor is not a valid heir: it has no clause
%% for the {'ETS-TRANSFER', ...} message a heir receives, and logs it as
%% unexpected. ice_sup starts one registered heir process (ice_table_heir,
%% see ice_sup) that accepts every transfer and holds the tables until
%% the VM goes away; any process may name it as the heir.
-spec table_heir() -> pid() | undefined.
table_heir() ->
    erlang:whereis(ice_table_heir).

%% The heir process: accepts table transfers, holds them, stops on request.
heir_loop() ->
    receive
        {'ETS-TRANSFER', _, _, _} -> heir_loop();
        stop -> ok
    end.

-spec start_heir() -> {ok, pid()} | {error, term()}.
start_heir() ->
    Pid = spawn_link(fun heir_loop/0),
    %% erlang:register/2 and erlang:whereis/1: this module's register/2
    %% and whereis-free surface must not shadow the BIFs here.
    try erlang:register(ice_table_heir, Pid) catch error:_ -> ok end,
    {ok, Pid}.

stop() ->
    case ets:info(?TABLE) of
        undefined -> ok;
        _ -> ets:delete(?TABLE)
    end.
