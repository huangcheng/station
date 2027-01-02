%%%-------------------------------------------------------------------
%% @doc The library roots, API port and Mnesia dir for playlists: the
%% station-only <playlists> element, parsed here and committed when the
%% config is loaded (see ice_hooks). The core never parses the element.
%% @end
%%%-------------------------------------------------------------------
-module(ice_playlists_hooks).

-include_lib("xmerl/include/xmerl.hrl").

-export([config_elements/0, config_loaded/0, parse_playlists/1, announce_roots/0, seed_roots/0]).

-spec config_elements() -> [{atom(), fun((term()) -> term())}].
config_elements() ->
    [{playlists, fun parse_playlists/1}].

%% Recorded, not committed: a config with no <playlists> must leave no stale
%% roots behind, so the commit happens in config_loaded/0.
-spec parse_playlists(term()) -> ok.
parse_playlists(#xmlElement{name = playlists, content = C}) ->
    Port = case first(C, port) of
        undefined -> undefined;
        #xmlElement{content = Pc} -> list_to_integer(text(Pc))
    end,
    Dir = case first(C, dir) of
        undefined -> undefined;
        #xmlElement{content = Dc} -> text(Dc)
    end,
    Roots = case first(C, library) of
        undefined -> [];
        #xmlElement{content = Lc} -> [text(R#xmlElement.content) || #xmlElement{name = root} = R <- elements(Lc)]
    end,
    %% Loopback unless told otherwise: the API is reachable only from
    %% inside the node until an operator names a wider interface.
    Bind = case first(C, bind) of
        undefined -> {127, 0, 0, 1};
        #xmlElement{content = Bc} ->
            {ok, Addr} = inet:parse_address(text(Bc)),
            Addr
    end,
    put(ice_playlists_config, #{port => Port, dir => Dir, roots => Roots, bind => Bind}),
    ok;
parse_playlists(_) ->
    put(ice_playlists_config, #{port => undefined, dir => undefined, roots => [], bind => {127, 0, 0, 1}}),
    ok.

-spec config_loaded() -> ok.
config_loaded() ->
    Config = case get(ice_playlists_config) of
        undefined -> #{port => undefined, dir => undefined, roots => []};
        C -> C
    end,
    erase(ice_playlists_config),
    ok = ice_library:set_config(Config),
    ok.

%% Serialize root changes through the index. It also sends the current
%% roots whenever it attaches to a new scanner, including at boot.
-spec announce_roots() -> ok.
announce_roots() ->
    case whereis(ice_library_index) of
        undefined -> ok;
        Pid -> Pid ! roots_changed, ok
    end.

%% Seed the roots on a fresh directory: the config's <library> is what a
%% new installation starts from. Once a row exists the stored value is
%% the one in force, and the config no longer overrides it.
-spec seed_roots() -> ok.
seed_roots() ->
    case ice_playlists_store:roots() of
        {ok, []} -> case ice_library:roots() of
                        [] -> ok;
                        Roots -> ice_playlists_store:set_roots(Roots)
                    end;
        _ -> ok
    end.

first(Content, Name) ->
    case [E || E <- elements(Content), E#xmlElement.name =:= Name] of
        [El | _] -> El;
        [] -> undefined
    end.

elements(Content) -> [E || #xmlElement{} = E <- Content].

text(Content) ->
    unicode:characters_to_list(iolist_to_binary([T#xmlText.value || #xmlText{} = T <- Content, T#xmlText.value =/= []])).
