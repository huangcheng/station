%%%-------------------------------------------------------------------
%% @doc The Mnesia schema behind playlists, and the runner that brings a
%% data directory up to the code's schema version.
%%
%% Mnesia has the primitives for a schema change (create_table,
%% add_table_index, transform_table) but no version and no runner; this
%% module supplies both: one version row, an ordered list of upgrade
%% functions, applied once each at start. A migration that fails stops
%% Mnesia and reports the failure, so the supervisor sees a crash rather
%% than a half-applied schema.
%%
%% Only curated data is migrated. The track index is derived from the
%% scan, so every migration drops it and the next catalog message refills
%% it; nothing that large is ever transformed under a lock.
%% @end
%%%-------------------------------------------------------------------
-module(ice_playlists_schema).

-include("ice_playlists.hrl").

-export([migrate/1, migrations/0, version/0]).
-export([inject_migration/2, uninject_migrations/0]).

-define(META, playout_meta).
-record(playout_meta, {key :: atom(), value :: term()}).

%% Apply every migration past the stored version, in order.
-spec migrate(file:filename()) -> ok | {error, term()}.
migrate(Dir) ->
    ok = filelib:ensure_dir(filename:join(Dir, "x")),
    application:load(mnesia),
    ok = application:set_env(mnesia, dir, Dir),
    %% mnesia is a declared dependency, so the release has it running
    %% before this app starts, with no schema and no directory. A schema
    %% is created on a node where Mnesia is not running, so stop it first;
    %% started here afterwards, it picks up the directory just set.
    stop_mnesia(),
    case mnesia:create_schema([node()]) of
        ok -> ok;
        {error, {_Node, {already_exists, _}}} -> ok
    end,
    ok = mnesia:start(),
    %% A schema names the node it was made for. A node that was renamed while
    %% this directory was in use finds another node's schema, reads no
    %% tables, and the station comes up with every playlist mount down.
    %% Refuse here, by name, before anything reads a table.
    case lists:member(node(), mnesia:system_info(db_nodes)) of
        true ->
            case ensure_meta() of
        ok ->
            case run_pending() of
                ok ->
                    %% Every time, not only when a migration ran: on a
                    %% directory that needs nothing, no table is waited
                    %% for otherwise, and the first read after boot would
                    %% race the load of a disc table.
                    case wait_for_tables() of
                        ok -> ok;
                        Error -> mnesia:stop(), {error, {tables, Error}}
                    end;
                Error -> mnesia:stop(), Error
            end;
        Error -> mnesia:stop(), Error
        end;
        false ->
            %% A schema with no nodes named is not this node's either, and
            %% must be refused rather than matched into a crash.
            Others = mnesia:system_info(db_nodes),
            mnesia:stop(),
            {error, {schema_node_mismatch, {Others, node()}}}
    end.

%% Stop Mnesia if it is running. is_running answers yes only once it is
%% up; stopping an application that is merely loaded is not an error.
stop_mnesia() ->
    case mnesia:system_info(is_running) of
        yes -> stopped = mnesia:stop(), ok;
        _ -> ok
    end,
    case application:stop(mnesia) of
        ok -> ok;
        {error, {not_started, mnesia}} -> ok
    end.

%% The version the data directory is at now.
-spec version() -> non_neg_integer().
version() ->
    case mnesia:transaction(fun() -> mnesia:read(?META, schema_version) end) of
        {atomic, [#playout_meta{value = V}]} -> V;
        {atomic, []} -> 0
    end.

%% The schema changes, oldest first. Version N takes the data from N-1 to N.
-spec migrations() -> [{pos_integer(), fun(() -> ok)}].
migrations() ->
    Inj = case get(injected_migrations) of undefined -> []; L -> L end,
    lists:keysort(1, Inj ++ base_migrations()).

base_migrations() ->
    [{1, fun create_tables/0},
     {2, fun create_roots_table/0},
     {3, fun create_trash_table/0}].

%% The trash table: what was deleted, for restoring and for expiring.
create_trash_table() ->
    {atomic, ok} = mnesia:create_table(trashed_file,
                                       [{attributes, record_info(fields, trashed_file)},
                                        {disc_copies, [node()]}]),
    ok.

%% The roots table, and its one row. In its own transaction, as every
%% migration is: create_table opens one of its own.
create_roots_table() ->
    {atomic, ok} = mnesia:create_table(library_roots,
                                       [{attributes, record_info(fields, library_roots)},
                                        {disc_copies, [node()]}]),
    {atomic, ok} = mnesia:transaction(fun() -> mnesia:write(library_roots, #library_roots{roots = []}, write) end),
    ok.

%% Test seam: a migration the tests define, merged into the list.
-spec inject_migration(pos_integer(), fun(() -> ok)) -> ok.
inject_migration(V, Fun) ->
    Inj = lists:keystore(V, 1, case get(injected_migrations) of undefined -> []; L -> L end, {V, Fun}),
    put(injected_migrations, Inj),
    ok.

-spec uninject_migrations() -> ok.
uninject_migrations() ->
    erase(injected_migrations),
    ok.

%% ------------------------------------------------------------------

ensure_meta() ->
    %% Both steps must succeed: a failed create or a table that never
    %% loads is returned here, not left to surface as a no_exists abort
    %% further on. The caller stops Mnesia on any error.
    Created = case lists:member(?META, mnesia:system_info(tables)) of
                 true -> ok;
                 false ->
                     case mnesia:create_table(?META, [{attributes, record_info(fields, playout_meta)}, {disc_copies, [node()]}]) of
                         {atomic, ok} -> ok;
                         {aborted, Reason} -> {error, {meta_table, Reason}}
                     end
             end,
    case Created of
        ok ->
            %% Always wait, created or not: a disc table that exists in
            %% the schema is not loaded the moment Mnesia starts, and a
            %% read before it loads finds it empty. A migrated directory
            %% would then read as version 0 and run every migration again.
            case mnesia:wait_for_tables([?META], 5000) of
                ok -> ok;
                Error -> {error, {meta_table, Error}}
            end;
        Error -> Error
    end.

run_pending() ->
    Pending = [{V, F} || {V, F} <- migrations(), V > version()],
    case run_all(Pending) of
        ok -> ok;
        Error -> Error
    end.

run_all([]) -> ok;
run_all([{V, F} | Rest]) ->
    %% The fun runs on its own: mnesia:create_table and transform_table
    %% open transactions of their own, and a nested one is aborted. A
    %% data migration opens its own transaction inside the fun. The
    %% version is written after, in its own transaction, so a failed fun
    %% leaves the stored version untouched.
    try F() of
        ok ->
            case mnesia:transaction(fun() -> mnesia:write(?META, #playout_meta{key = schema_version, value = V}, write) end) of
                {atomic, ok} -> run_all(Rest);
                {aborted, Reason} -> mnesia:stop(), {error, {migration, V, Reason}}
            end;
        Other -> mnesia:stop(), {error, {migration, V, {returned, Other}}}
    catch
        Class:Reason -> mnesia:stop(), {error, {migration, V, {Class, Reason}}}
    end.

create_tables() ->
    Tables = [{playlist, record_info(fields, playlist), disc_copies, []},
              {playlist_entry, record_info(fields, playlist_entry), disc_copies, [playlist]},
              {track, record_info(fields, track), ram_copies, []}],
    [case mnesia:create_table(Name, [{attributes, Fields}, {Type, [node()]}, {index, Index}]) of
         {atomic, ok} -> ok;
         {aborted, {already_exists, Name}} -> ok;
         {aborted, Reason} -> mnesia:abort({Name, Reason})
     end || {Name, Fields, Type, Index} <- Tables],
    ok = wait_for_tables(),
    ok.

%% Every table the schema holds, not a named list: a migration that adds
%% a table would otherwise leave it unloaded when migrate returns, and the
%% first read after a restart would find it missing. schema is Mnesia's
%% own and is never waited for.
wait_for_tables() ->
    Tables = [T || T <- mnesia:system_info(tables), T =/= schema],
    case mnesia:wait_for_tables(Tables, 5000) of
        ok -> ok;
        Error -> mnesia:abort(Error)
    end.
