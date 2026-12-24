%%% The Mnesia schema behind playlists: created by a migration runner that
%%% applies each version once, and the store operations over it.
-module(ice_playlists_store_tests).

-include_lib("eunit/include/eunit.hrl").
-include("ice_playlists.hrl").

%% A fresh directory per test: Mnesia is per VM, so each test must own its
%% schema and remove it afterwards, or the next test's create_schema lands
%% on the previous one's leftovers.
%% One directory per test. A macro that called dir() at every use gave a
%% test that names ?DIR twice two directories, and its second migrate ran
%% on an empty one; so ?DIR is bound once, by with_cleanup.
-define(DIR, get(zz_dir)).

dir() ->
    filename:join(os:getenv("TMPDIR", "/tmp"), "playlists-store-" ++
                  integer_to_list(erlang:unique_integer([positive]))).

fresh_dir_creates_schema_v1_test() ->
    ?assertEqual(ok, ice_playlists_schema:migrate(?DIR)),
    ?assertEqual(disc_copies, mnesia:table_info(playlist, storage_type)),
    ?assertEqual(disc_copies, mnesia:table_info(playlist_entry, storage_type)),
    ?assertEqual(ram_copies, mnesia:table_info(track, storage_type)),
    ?assertEqual(1, version()),
    stop().

%% A second start finds the version row and runs nothing.
migration_runs_once_test() ->
    with_cleanup(fun() ->
    ok = ice_playlists_schema:migrate(?DIR),
    put(migration_runs, 0),
    ok = ice_playlists_schema:migrate(?DIR),
    ?assertEqual(1, version()),
    ?assertEqual(0, get(migration_runs)),
    ok
    end).

%% A migration that raises stops Mnesia and reports the failure, so the
%% supervisor restarts instead of running on a half-applied schema. The
%% stored version is unchanged, which can only be read after a restart.
failed_migration_refuses_test() ->
    with_cleanup(fun() ->
    ok = ice_playlists_schema:migrate(?DIR),
    ok = inject_migration(2, fun() -> error(boom) end),
    ?assertMatch({error, {migration, 2, _}}, ice_playlists_schema:migrate(?DIR)),
    ?assertEqual(no, mnesia_system_running()),
    uninject_migration(),
    %% Recover the way a supervisor restart would: run migrate again. It
    %% finds the schema, starts Mnesia, sees nothing pending, and the
    %% stored version is still 1.
    ?assertEqual(ok, ice_playlists_schema:migrate(?DIR)),
    ?assertEqual(1, version()),
    ok
    end).

%% A migration that runs after v1 does run exactly once, then bumps the
%% version so it never runs again.
second_migration_applies_once_test() ->
    with_cleanup(fun() ->
    ok = ice_playlists_schema:migrate(?DIR),
    put(migration_runs, 0),
    ok = inject_migration(2, fun() -> put(migration_runs, get(migration_runs) + 1), ok end),
    ok = ice_playlists_schema:migrate(?DIR),
    ok = ice_playlists_schema:migrate(?DIR),
    ?assertEqual(2, version()),
    ?assertEqual(1, get(migration_runs)),
    uninject_migration(),
    ok
    end).

create_and_replace_test() ->
    with_cleanup(fun() ->
    with_store(),
    ?assertMatch({ok, _}, ice_playlists_store:create("genshin", sorted,
                                                    [{genre, "Soundtrack"}])),
    ?assertEqual({error, exists}, ice_playlists_store:create("genshin", sorted, [])),
    ?assertMatch({ok, #playlist{name = "genshin", order = sorted}},
                 ice_playlists_store:get("genshin")),
    ?assertEqual([{genre, "Soundtrack"}], ice_playlists_store:entries("genshin")),
    ?assertEqual(ok, ice_playlists_store:replace("genshin", shuffle,
                                                 [{artist, "HOYO-MiX"}, {folder, "/x"}])),
    ?assertMatch([{artist, "HOYO-MiX"}, {folder, "/x"}],
                 ice_playlists_store:entries("genshin")),
    ?assertMatch({ok, #playlist{order = shuffle}}, ice_playlists_store:get("genshin")),
    ?assertEqual({error, not_found}, ice_playlists_store:get("nope")),
    ?assertEqual({error, not_found}, ice_playlists_store:replace("nope", sorted, [])),
    ok
    end).

delete_cascades_entries_test() ->
    with_cleanup(fun() ->
    with_store(),
    {ok, _} = ice_playlists_store:create("a", sorted, [{genre, "G"}]),
    {ok, _} = ice_playlists_store:create("b", sorted, [{genre, "G"}]),
    ?assertEqual(ok, ice_playlists_store:delete("a")),
    ?assertEqual({error, not_found}, ice_playlists_store:get("a")),
    ?assertEqual([], mnesia:dirty_select(playlist_entry, [{#playlist_entry{playlist = "a", _ = '_'}, [], [true]}])),
    ?assertMatch({ok, _}, ice_playlists_store:get("b")),
    ?assertEqual({error, not_found}, ice_playlists_store:delete("a")),
    ok
    end).

tracks_round_trip_test() ->
    with_cleanup(fun() ->
    with_store(),
    ok = ice_playlists_store:set_tracks([#track{ref = "r1", title = "T1", genre = "G"},
                                         #track{ref = "r2", title = "T2", genre = "Other"}]),
    ?assertEqual(2, length(ice_playlists_store:tracks())),
    ?assertMatch([#track{ref = "r1"}],
                 ice_playlists_store:find(fun(#track{genre = G}) -> G =:= "G" end)),
    %% Replacing the index drops what is no longer in the library.
    ok = ice_playlists_store:set_tracks([#track{ref = "r2", title = "T2"}]),
    ?assertMatch([#track{ref = "r2"}], ice_playlists_store:tracks()),
    ok
    end).

%% Every write reaches the subscribers as {playlist_changed, Name,
%% Order, Refs}: a create, a replace, a rescan of the library, and a
%% delete with an empty list. Refs, not records: playout must not need
%% ice_ext's record definition to read the message.
subscribers_hear_every_change_test() ->
    with_cleanup(fun() ->
    with_store(),
    ok = ice_playlists_store:set_tracks([#track{ref = "r1", genre = "G"},
                                         #track{ref = "r2", genre = "Other"}]),
    {ok, _} = ice_playlists_store:start_link(),
    ok = ice_playlists_store:subscribe(self()),
    {ok, _} = ice_playlists_store:create("p", sorted, [{genre, "G"}]),
    ?assertMatch({playlist_changed, "p", sorted, ["r1"]}, recv_change()),

    %% a rescan changes what the selectors match, so it is published too
    ok = ice_playlists_store:set_tracks([#track{ref = "r1", genre = "G"}, #track{ref = "r2", genre = "G"},
                                         #track{ref = "r3", genre = "Other"}]),
    ?assertMatch({playlist_changed, "p", sorted, ["r1", "r2"]}, recv_change()),

    ok = ice_playlists_store:replace("p", sorted, [{genre, "Other"}]),
    ?assertMatch({playlist_changed, "p", sorted, ["r3"]}, recv_change()),

    ok = ice_playlists_store:delete("p"),
    ?assertMatch({playlist_changed, "p", sorted, []}, recv_change()),
    ok
    end).

%% A subscriber may register by plain message, not only by call: the
%% bridge in playout must not call into ice_ext. It hears a change like a
%% caller does. A subscriber that dies is dropped from the list.
subscribe_by_message_test() ->
    with_cleanup(fun() ->
    with_store(),
    {ok, _} = ice_playlists_store:start_link(),
    ok = ice_playlists_store:set_tracks([#track{ref = "r1", genre = "G"}]),
    %% a message, as playout's bridge sends it
    ice_playlists_store ! {subscribe, self()},
    ok = ice_test_helpers:await(fun() -> gen_server:call(ice_playlists_store, subscribers) end, [self()], 50),
    {ok, _} = ice_playlists_store:create("p", sorted, [{genre, "G"}]),
    ?assertMatch({playlist_changed, "p", sorted, ["r1"]}, recv_change()),
    %% a subscriber that goes away is forgotten
    Watcher = spawn(fun() -> receive stop -> ok end end),
    ice_playlists_store ! {subscribe, Watcher},
    ok = ice_test_helpers:await(fun() -> length(gen_server:call(ice_playlists_store, subscribers)) end, 2, 50),
    Watcher ! stop,
    ok = ice_test_helpers:await(fun() -> gen_server:call(ice_playlists_store, subscribers) end, [self()], 100),
    ok
    end).

%% ---- helpers ----

%% Mnesia is per VM: a test that fails mid-way must still stop it and drop
%% its schema, or every test after it is cancelled.
recv_change() ->
    receive
        {playlist_changed, _, _, _} = M -> M
    after 2000 -> throw(no_playlist_changed_message)
    end.

with_cleanup(Fun) ->
    put(zz_dir, dir()),
    try Fun()
    after
        %% a test that started the store process stops it, so it does not
        %% outlive the test and keep Mnesia up
        case whereis(ice_playlists_store) of
            undefined -> ok;
            _ -> gen_server:stop(ice_playlists_store)
        end,
        case mnesia:system_info(is_running) of
            yes -> stop();
            _ -> ok
        end,
        erase(zz_dir)
    end.

with_store() ->
    ?assertEqual(ok, ice_playlists_schema:migrate(?DIR)),
    ok = ice_playlists_store:clear().

stop() ->
    _ = mnesia:stop(),
    %% is_running answers `no` once stopped; delete_schema raises while Mnesia
    %% is still settling, and it takes the node list, not the directory.
    no = wait_stopped(100),
    ok = mnesia:delete_schema([node()]),
    ok.

wait_stopped(0) -> timeout;
wait_stopped(N) ->
    case mnesia:system_info(is_running) of
        no -> no;
        _ -> timer:sleep(20), wait_stopped(N - 1)
    end.

start_mnesia() ->
    ok = mnesia:start(),
    ok = mnesia:wait_for_tables([playlist, playlist_entry, track, playout_meta], 5000).

version() ->
    {atomic, [{playout_meta, schema_version, V}]} =
        mnesia:transaction(fun() -> mnesia:read(playout_meta, schema_version) end),
    V.
inject_migration(V, Fun) -> ice_playlists_schema:inject_migration(V, Fun).
uninject_migration() -> ice_playlists_schema:uninject_migrations().

mnesia_system_running() ->
    mnesia:system_info(is_running).
