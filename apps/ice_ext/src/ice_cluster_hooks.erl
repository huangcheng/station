%%%-------------------------------------------------------------------
%% @doc The cluster's hooks into the Icecast core (see ice_hooks).
%%
%% Every station-only decision about a mount, a listener or the config
%% lives here rather than in the core: where a mount lives when it is not
%% local, which <mount> settings apply, where a listener's counter bump
%% goes, what a listener does when its mount is gone, and the <cluster>
%% config element.
%% @end
%%%-------------------------------------------------------------------
-module(ice_cluster_hooks).

-include_lib("xmerl/include/xmerl.hrl").

-export([config_elements/0, config_loaded/0, mount_up/4, mount_down/2, whereis_mount/2,
         mount_settings/2, listener_bump/4, mount_lost/2, stats_changed/2, parse_cluster/1]).
-define(PUBLISH_MIN_MS, 250).

%% The station-only <cluster> element: one <node> per peer this node
%% connects to. The core never parses it; it hands the element to
%% parse_cluster/1, which keeps the result for ice_cluster:configured_nodes/0.
-spec config_elements() -> [{atom(), fun((term()) -> term())}].
config_elements() ->
    [{cluster, fun parse_cluster/1}].

-spec parse_cluster(term()) -> ok.
parse_cluster(#xmlElement{content = C}) ->
    %% Recorded, not committed: a config with no <cluster> must leave no
    %% stale peers behind, so the commit happens in config_loaded/0,
    %% which runs for every config.
    Nodes = [text(Node#xmlElement.content) || #xmlElement{name = node} = Node <- elements(C)],
    put(ice_cluster_nodes, Nodes),
    ok.

-spec config_loaded() -> ok.
config_loaded() ->
    ice_cluster:set_nodes(case get(ice_cluster_nodes) of undefined -> []; N -> N end),
    erase(ice_cluster_nodes),
    ok.

%% A mount came up on this node: tell every peer, as if it had just
%% announced itself to them.
-spec mount_up(binary(), pid(), #{binary() => binary()}, #{atom() => term()}) -> ok.
mount_up(Mount, Pid, Props, Settings) ->
    %% By node name, so a peer that is connected but has not yet joined the
    %% pg scope still hears it: an announcement lost in that window was
    %% lost for good.
    ice_cluster:notify({mount_up, Mount, Pid, Props, Settings}).

%% A mount on this node is gone: tell every peer.
-spec mount_down(binary(), pid()) -> ok.
mount_down(Mount, Pid) ->
    ice_cluster:notify({mount_down, Mount, Pid}).

%% A mount the core does not have may live on a peer.
-spec whereis_mount(binary(), pid() | undefined) -> pid() | undefined | default.
whereis_mount(Mount, Local) when is_pid(Local) -> Local;
whereis_mount(Mount, undefined) ->
    case ice_cluster_registry:whereis(Mount) of
        undefined -> default;
        Pid -> Pid
    end.

%% A mount's <mount> block applies on the node the source connected to;
%% a peer keeps a copy, so the settings hold on every node and still hold
%% when that node is lost. This node's own block for the mount wins; a
%% type="default" block answers every name and so must not mask the copy.
-spec mount_settings(binary(), {ok, map()} | default) -> {ok, map()} | default.
mount_settings(_Mount, {ok, #{mount_type := normal}} = Own) -> Own;
mount_settings(Mount, Own) ->
    case ice_cluster_registry:settings(Mount) of
        {ok, S} -> {ok, S};
        default -> Own
    end.

%% A listener's counter bump goes to the mount's home node, which owns
%% the counters; a local mount is bumped here.
-spec listener_bump(binary(), pid() | undefined, atom(), integer()) -> ok.
listener_bump(_Mount, MountPid, Key, N) when is_pid(MountPid), node(MountPid) =/= node() ->
    MountPid ! {stats_bump, Key, N},
    ok;
listener_bump(Mount, _MountPid, Key, N) ->
    ok = ice_stats:bump({Key, Mount}, N),
    stats_changed(Mount, [Key]).

%% A mount's counters moved on this node, its home: publish the absolute
%% values to every peer so each node renders the same numbers. Listener
%% and title changes go at once; the byte counters that move on every
%% chunk at most every ?PUBLISH_MIN_MS per mount.
-spec stats_changed(binary(), [atom()]) -> ok.
stats_changed(Mount, Changed) ->
    case lists:all(fun(K) -> K =:= bytes_read orelse K =:= bytes_sent end, Changed) of
        true -> publish_throttled(Mount);
        false -> publish_now(Mount)
    end.

publish_now(Mount) ->
    do_publish(Mount),
    put({published, Mount}, erlang:monotonic_time(millisecond)).

publish_throttled(Mount) ->
    Now = erlang:monotonic_time(millisecond),
    Last = case get({published, Mount}) of undefined -> 0; T -> T end,
    case Now - Last >= ?PUBLISH_MIN_MS of
        true -> do_publish(Mount), put({published, Mount}, Now);
        false -> ok
    end.

%% Runs in whichever process reported the change; peers apply the values.
do_publish(Mount) ->
    case ice_cluster:peers() of
        [] -> ok;
        Peers ->
            Keys = [listeners, listener_peak, slow_listeners, bytes_read, bytes_sent],
            Counters = [{K, ice_stats:get({K, Mount})} || K <- Keys] ++
                       [{stream_start, ice_stats:get({stream_start, Mount})}],
            Props = case ice_stats:get_source(Mount) of undefined -> #{}; P -> P end,
            [P ! {stats_publish, Mount, Counters, Props} || P <- Peers],
            ok
    end.

%% A mount is gone and its node resolved its fallback to Dest. When the
%% home node had none, a listener on another node still has its own
%% chain to try: the settings the mount carried let this node resolve it.
-spec mount_lost(binary(), binary() | none) -> binary() | none | default.
mount_lost(Mount, none) ->
    case ice_fallback:resolve(Mount) of
        {mount, Dest} -> Dest;
        _ -> default
    end;
mount_lost(_Mount, Dest) -> default.

%% ------------------------------------------------------------------

%% Child elements of a content list, dropping whitespace text nodes.
elements(C) when is_list(C) ->
    [E || #xmlElement{} = E <- C].

text([#xmlText{value = V} | _]) -> V;
text(_) -> "".
