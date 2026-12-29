%%% The Console gateway owns persistent exclusions. A managed node also
%%% receives the fleet exclusions with its grant. Files are replaced before
%%% publishing a policy, so a failed write never looks like a successful cut.
-module(ice_peer_policy).

-export([load/0, removed/0, allowed/1, update/2, sync/1]).

-spec load() -> ok.
load() ->
    Names = case ice_library:dir() of
        undefined -> [];
        Dir ->
            case file:read_file(path(Dir)) of
                {ok, Data} ->
                    Values = json:decode(Data),
                    true = valid(Values),
                    Values;
                {error, enoent} -> [];
                {error, Reason} -> error({read_peer_policy, Reason})
            end
    end,
    persistent_term:put(?MODULE, Names).

-spec removed() -> [binary()].
removed() -> persistent_term:get(?MODULE, []).

-spec allowed(atom() | binary()) -> boolean().
allowed(Node) when is_atom(Node) -> allowed(atom_to_binary(Node, utf8));
allowed(Name) -> not lists:member(Name, removed()).

%% Serialized by ice_cluster. Never convert a request value into an atom.
-spec update(binary(), boolean()) -> ok | {error, term()}.
update(Name, Remove) ->
    case valid([Name]) of
        false -> {error, invalid_node};
        true when Remove -> save(lists:usort([Name | removed()]));
        true -> save(lists:delete(Name, removed()))
    end.

-spec sync(term()) -> ok | {error, term()}.
sync(Names) ->
    case ice_edge:enabled() andalso valid(Names) of
        true -> save(lists:usort(Names));
        false -> {error, invalid_policy}
    end.

valid(Names) when is_list(Names) ->
    Local = atom_to_binary(node(), utf8),
    lists:all(fun(N) ->
        is_binary(N) andalso N =/= Local andalso
        re:run(N, <<"^[A-Za-z0-9_-]{1,64}@[A-Za-z0-9][A-Za-z0-9.-]{0,126}$">>,
               [{capture, none}]) =:= match
    end, Names);
valid(_) -> false.

path(Dir) -> filename:join(Dir, "station-removed.json").

save(Names) ->
    Old = removed(),
    case {Names =:= Old, ice_library:dir()} of
        {true, _} -> ok;
        {false, undefined} -> {error, no_storage};
        {false, Dir} ->
            File = path(Dir),
            Temp = File ++ ".next",
            case file:write_file(Temp, json:encode(Names), [sync]) of
                ok ->
                    case file:rename(Temp, File) of
                        ok ->
                            persistent_term:put(?MODULE, Names),
                            [erlang:disconnect_node(N) || N <- nodes(), not allowed(N)],
                            case Old -- Names of
                                [] -> ok;
                                _ -> self() ! connect, ok
                            end;
                        Error -> Error
                    end;
                Error -> Error
            end
    end.
