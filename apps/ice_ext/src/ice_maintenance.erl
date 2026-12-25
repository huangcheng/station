%%%-------------------------------------------------------------------
%% @doc The actions that change the library, done by the station. A file
%% is never deleted outright: it is moved to a trash directory, where it
%% can be restored, and it is expired after a grace period. Every action
%% is written to an audit file first, so there is a record even when the
%% action fails.
%%
%% The order of a delete is the contract: audit, stop the track if it is
%% playing, move the file. Nothing but the station touches the library;
%% the console only asks.
%% @end
%%%-------------------------------------------------------------------
-module(ice_maintenance).

-export([trash_dir/0, audit_file/0, audit/2, delete/1, restore/1, empty_trash/0, expire/0]).

-include("ice_playlists.hrl").

-define(GRACE_DAYS, 30).

%% The trash, on the playlists volume, beside the playlists themselves.
-spec trash_dir() -> file:filename().
trash_dir() -> filename:join(ice_library:dir(), "trash").

-spec audit_file() -> file:filename().
audit_file() -> filename:join(ice_library:dir(), "audit.log").

%% Move a library file to the trash. A ref the library does not have is
%% not_found; a zip member is refused, since one member cannot leave an
%% archive without rewriting it; a trash that cannot be made is storage.
-spec delete(string()) -> {ok, #{id => binary(), path => file:filename()}} |
                          {error, not_found | {zip_member, string()} | {storage, term()}}.
delete(Ref) ->
    case lists:keyfind(Ref, #track.ref, ice_playlists_store:tracks()) of
        #track{kind = zip_member} ->
            %% "zip:<archive>!<member>": the archive is what would be rewritten
            %% the archive is everything before the first "!", after "zip:"
            ["zip:" ++ Archive, _Member] = string:split(Ref, "!"),
            {error, {zip_member, Archive}};
        #track{} ->
            case audit(delete, Ref) of
                ok -> stop_playing(Ref), move_to_trash(Ref);
                {error, Reason} -> {error, {storage, {audit, Reason}}}
            end;
        false ->
            {error, not_found}
    end.

%% Put a trashed file back where it came from.
-spec restore(binary()) -> ok | {error, not_found | {storage, term()}}.
restore(Id) ->
    case mnesia:dirty_read(trashed_file, Id) of
        [#trashed_file{ref = Ref, trash_path = Trash}] ->
            case file:rename(Trash, Ref) of
                ok ->
                    %% audited once it has happened: a failed restore is
                    %% audited as that, below
                    audit(restore, Ref),
                    {atomic, ok} = mnesia:transaction(fun() -> mnesia:delete({trashed_file, Id}) end),
                    ok;
                {error, Reason} ->
                    audit(restore_failed, Ref, Reason),
                    {error, {storage, Reason}}
            end;
        [] ->
            {error, not_found}
    end.

%% Remove every file in the trash for good.
-spec empty_trash() -> {ok, non_neg_integer()}.
empty_trash() ->
    Rows = mnesia:dirty_select(trashed_file, [{#trashed_file{_ = '_'}, [], ['$_']}]),
    [begin _ = file:delete(T#trashed_file.trash_path) end || T <- Rows],
    {atomic, ok} = mnesia:transaction(fun() -> mnesia:clear_table(trashed_file) end),
    audit(trash_emptied, integer_to_list(length(Rows))),
    {ok, length(Rows)}.

%% Remove the files that have been in the trash longer than the grace
%% period. Runs at boot.
-spec expire() -> {ok, non_neg_integer()}.
expire() ->
    Cutoff = erlang:system_time(second) - ?GRACE_DAYS * 24 * 60 * 60,
    Rows = [T || #trashed_file{at = At} = T <- mnesia:dirty_select(trashed_file, [{#trashed_file{_ = '_'}, [], ['$_']}]), At < Cutoff],
    [begin
         _ = file:delete(T#trashed_file.trash_path),
         {atomic, ok} = mnesia:transaction(fun() -> mnesia:delete({trashed_file, T#trashed_file.id}) end)
     end || T <- Rows],
    case Rows of
        [] -> ok;
        _ -> audit(trash_expired, integer_to_list(length(Rows)))
    end,
    {ok, length(Rows)}.

%% ------------------------------------------------------------------

stop_playing(Ref) ->
    case whereis(playout_instances) of
        undefined -> ok;
        Pid ->
            Ref0 = make_ref(),
            Pid ! {skip_track, self(), Ref, Ref0},
            receive
                {skip_track, Ref0, ok} -> ok
            after 2000 -> ok
            end
    end.

move_to_trash(Ref) ->
    case make_trash_dir() of
        {error, Reason} ->
            audit(delete_failed, Ref, Reason),
            {error, {storage, Reason}};
        ok ->
            move_to_trash(Ref, binary:encode_hex(crypto:strong_rand_bytes(8)))
    end.

move_to_trash(Ref, Id) ->
    %% a plain string name: filename:join does not take a binary component
    Trash = filename:join(trash_dir(), binary_to_list(Id) ++ "-" ++ filename:basename(Ref)),
    case file:rename(Ref, Trash) of
        ok ->
            Row = #trashed_file{id = Id, ref = Ref, trash_path = Trash, at = erlang:system_time(second)},
            {atomic, ok} = mnesia:transaction(fun() -> mnesia:write(trashed_file, Row, write) end),
            %% a file that is gone is no problem to play
            case whereis(ice_playlists_store) of
                undefined -> ok;
                Pid -> Pid ! {problem, Ref, solved}
            end,
            {ok, #{id => Id, path => Trash}};
        {error, Reason} ->
            audit(delete_failed, Ref, Reason),
            {error, {storage, Reason}}
    end.

%% A trash path that already exists is fine; anything else is returned,
%% so the caller can audit the failure and answer storage, rather than
%% crash the request that asked.
make_trash_dir() ->
    case file:make_dir(trash_dir()) of
        ok -> ok;
        {error, eexist} -> ok;
        {error, Reason} -> {error, Reason}
    end.

%% One JSON object per line, appended: the record exists even when the
%% action that follows fails.
audit(Action, Target) -> audit(Action, Target, null).

%% The row is written before the action; a file that cannot be written
%% is returned, and the action that depended on the record does not run:
%% an unaudited deletion is worse than a refused one.
audit(Action, Target, Detail) ->
    Row = #{<<"at">> => erlang:system_time(second), <<"action">> => atom_to_binary(Action, utf8),
            <<"target">> => unicode:characters_to_binary(Target), <<"detail">> => detail(Detail)},
    case filelib:ensure_dir(audit_file()) of
        ok -> file:write_file(audit_file(), [[json:encode(Row), $\n]], [append, sync]);
        Error -> Error
    end.

detail(null) -> null;
detail(Reason) when is_atom(Reason) -> atom_to_binary(Reason, utf8);
detail(Reason) -> iolist_to_binary(io_lib:format("~w", [Reason])).
