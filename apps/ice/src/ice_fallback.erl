%%%-------------------------------------------------------------------
%% @doc Fallback resolution, aligned to the docs' fallback-mount,
%% fallback-override and fallback-when-full.
%%
%% A mount's fallback is a chain: the named mount, then that mount's own
%% fallback, and so on, stopping at the first live mount or at a file in
%% webroot (which is streamed, repeating, as a transient mount).
%% @end
%%%-------------------------------------------------------------------
-module(ice_fallback).

-export([resolve/1, resolve/2, resolve/3, target/1, override/1, when_full/1]).

%% Where a listener for Mount should go when Mount has no source:
%%   {mount, LiveMount} | {file, Path} | none. Visited guards against loops.
-spec resolve(binary()) -> {mount, binary()} | {file, file:filename()} | none.
resolve(Mount) ->
    resolve(Mount, [Mount]).

%% Own is the mount's runtime fallback, known when resolving from its own
%% terminate.
resolve(Mount, Own, Visited0) ->
    put(ice_fallback_own, Own),
    R = resolve(Mount, Visited0),
    erase(ice_fallback_own),
    R.

resolve(Mount, Visited) ->
    case target(Mount) of
        undefined ->
            none;
        Name ->
            Bin = unicode:characters_to_binary(Name),
            case lists:member(Bin, Visited) of
                true ->
                    none;
                false ->
                    case ice_mount:whereis_mount(Bin) of
                        undefined ->
                            case webroot_file(Name) of
                                {ok, Path} -> {file, Path};
                                none -> resolve(Bin, [Bin | Visited])
                            end;
                        _ ->
                            {mount, Bin}
                    end
            end
    end.

%% The configured fallback-mount of Mount, from config or a runtime set.
%% Inside a mount's own terminate the runtime lookup would call itself, so
%% the mount marks its process and only the config is consulted then.
target(Mount) ->
    Runtime = case {get(ice_mount_self), get(ice_fallback_own)} of
        {Mount, Own} when Own =/= undefined -> Own;
        {Mount, _} -> undefined;
        _ -> ice_mount:fallback(Mount)
    end,
    case Runtime of
        undefined ->
            case ice_hooks:mount_settings(Mount, ice_config:mount(Mount)) of
                {ok, #{fallback_mount := F}} -> F;
                _ -> undefined
            end;
        F ->
            F
    end.

webroot_file(Name) ->
    Web = maps:get(webroot, ice_config:get(paths), "./web"),
    Path = filename:join(Web, Name),
    case filelib:is_regular(Path) of
        true -> {ok, Path};
        false -> none
    end.

%% fallback-override: a source just attached to Mount; pull back any
%% listeners sitting on Mount's fallback chain.
override(Mount) ->
    case ice_hooks:mount_settings(Mount, ice_config:mount(Mount)) of
        {ok, #{fallback_override := "1"}} ->
            chain_targets(Mount, [Mount]);
        _ ->
            ok
    end.

chain_targets(Mount, Visited) ->
    case target(Mount) of
        undefined -> ok;
        Name ->
            Bin = unicode:characters_to_binary(Name),
            case lists:member(Bin, Visited) of
                true -> ok;
                false ->
                    ice_mount:move_listeners(Bin, Mount),
                    chain_targets(Bin, [Bin | Visited])
            end
    end.

%% fallback-when-full: true when a full Mount sends new listeners on.
when_full(Mount) ->
    case ice_hooks:mount_settings(Mount, ice_config:mount(Mount)) of
        {ok, #{fallback_when_full := "1"}} -> true;
        _ -> false
    end.
