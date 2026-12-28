%%% The maintenance actions, done by the station: a file is stopped,
%%% moved to the trash, and audited, in that order. Nothing but the
%%% station touches the library.
-module(ice_maintenance_tests).

-include_lib("eunit/include/eunit.hrl").
-include("ice_playlists.hrl").

-define(TRASH_GRACE_DAYS, 30).

maintenance_test_() ->
    [{timeout, 30, {"a playing file is stopped, trashed and audited", fun playing_file_is_stopped_trashed_and_audited/0}},
     {timeout, 30, {"a file the library lacks is not found, and nothing is audited", fun unknown_file_is_not_found/0}},
     {timeout, 30, {"an unwritable trash is storage, and the file stays", fun unwritable_trash_keeps_the_file/0}},
     {timeout, 30, {"a restored file comes back and is audited", fun restored_file_comes_back/0}},
     {timeout, 30, {"a zip member is refused, and its archive named", fun zip_member_is_refused/0}},
     {timeout, 30, {"an audit file that cannot be written refuses the delete", fun audit_failure_refuses_the_delete/0}},
     {timeout, 30, {"a restore that cannot put the file back is audited as failed", fun failed_restore_is_audited_as_failed/0}}].

%% The order is the point: the audit row exists before the file moves,
%% the playing track is told to stop, and the file is in the trash.
playing_file_is_stopped_trashed_and_audited() ->
    with_store(fun(Dir) ->
        Src = make_file(Dir, "a.flac"),
        ok = ice_playlists_store:set_tracks([#track{ref = Src, title = "A", kind = file}]),
        %% a stand-in for the bridge: it receives the skip request and answers
        register(playout_instances, self()),
        {ok, #{id := Id, path := Trash}} = ice_maintenance:delete(Src),
        receive {skip_track, From, Src, R0} -> From ! {skip_track, R0, ok} after 2000 -> error(no_skip_request) end,
        ?assertNot(filelib:is_regular(Src)),
        ?assert(filelib:is_regular(Trash)),
        %% the audit row was written before the move: it is first in the file
        [First | _] = audit_rows(Dir),
        ?assertEqual(<<"delete">>, maps:get(<<"action">>, First)),
        ?assertEqual(list_to_binary(Src), maps:get(<<"target">>, First)),
        %% the trash holds exactly that file, under the id returned
        {ok, [Row]} = ice_playlists_store:trash(),
        ?assertEqual(Id, Row#trashed_file.id),
        ?assertEqual(Src, Row#trashed_file.ref),
        unregister(playout_instances)
    end).

%% Deleting a ref the library does not have changes nothing.
unknown_file_is_not_found() ->
    with_store(fun(Dir) ->
        ?assertEqual({error, not_found}, ice_maintenance:delete("/no/such.flac")),
        ?assertEqual([], audit_rows(Dir))
    end).

%% When the trash cannot be made, the file is untouched and the failure
%% is audited: an operator learns why nothing happened.
unwritable_trash_keeps_the_file() ->
    with_store(fun(Dir) ->
        Src = make_file(Dir, "a.flac"),
        ok = ice_playlists_store:set_tracks([#track{ref = Src, title = "A", kind = file}]),
        %% a file where the trash directory should be: make_dir fails
        ok = file:write_file(ice_maintenance:trash_dir(), <<"not a directory">>),
        ?assertMatch({error, {storage, _}}, ice_maintenance:delete(Src)),
        ?assert(filelib:is_regular(Src)),
        [_ | _] = Rows = audit_rows(Dir),
        ?assertEqual(<<"delete_failed">>, maps:get(<<"action">>, lists:last(Rows)))
    end).

%% Restore puts the file back where it was and clears the trash row.
restored_file_comes_back() ->
    with_store(fun(Dir) ->
        Src = make_file(Dir, "a.flac"),
        ok = ice_playlists_store:set_tracks([#track{ref = Src, title = "A", kind = file}]),
        {ok, #{id := Id}} = ice_maintenance:delete(Src),
        ?assertNot(filelib:is_regular(Src)),
        ok = ice_maintenance:restore(Id),
        ?assert(filelib:is_regular(Src)),
        ?assertEqual({ok, []}, ice_playlists_store:trash()),
        ?assertEqual(<<"restore">>, maps:get(<<"action">>, lists:last(audit_rows(Dir))))
    end).

%% One member of a zip album cannot go without rewriting the archive.
zip_member_is_refused() ->
    with_store(fun(Dir) ->
        Ref = "zip:" ++ filename:join(Dir, "album.zip") ++ "!x/01.flac",
        ok = ice_playlists_store:set_tracks([#track{ref = Ref, title = "Z", kind = zip_member}]),
        ?assertMatch({error, {zip_member, _}}, ice_maintenance:delete(Ref))
    end).

%% An audit file that cannot be written refuses the delete: an unaudited
%% deletion is worse than a refused one. Nothing is moved.
audit_failure_refuses_the_delete() ->
    with_store(fun(Dir) ->
        Src = make_file(Dir, "a.flac"),
        ok = ice_playlists_store:set_tracks([#track{ref = Src, title = "A", kind = file}]),
        %% the config's dir is a regular file, so audit.log cannot be made
        ok = file:write_file(filename:join(Dir, "audit-is-a-file"), <<"x">>),
        ok = ice_library:set_config(#{port => 0, dir => filename:join(Dir, "audit-is-a-file"),
                                      roots => [], bind => {127, 0, 0, 1}}),
        ?assertMatch({error, {storage, {audit, _}}}, ice_maintenance:delete(Src)),
        ?assert(filelib:is_regular(Src))
    end).

%% The file's old place has been taken, so the rename back fails: the
%% file stays in the trash, and the audit says the restore failed, with
%% the reason, rather than recording a restore that did not happen.
failed_restore_is_audited_as_failed() ->
    with_store(fun(Dir) ->
        Src = make_file(Dir, "a.flac"),
        ok = ice_playlists_store:set_tracks([#track{ref = Src, title = "A", kind = file}]),
        {ok, #{id := Id}} = ice_maintenance:delete(Src),
        %% something now sits where the file was
        ok = file:write_file(Src, <<"in the way">>),
        %% a rename onto an existing file succeeds on Unix, so the old place
        %% is made a directory instead, which a file cannot be renamed onto
        file:delete(Src),
        ok = file:make_dir(Src),
        ?assertMatch({error, {storage, _}}, ice_maintenance:restore(Id)),
        ?assertMatch({ok, [_]}, ice_playlists_store:trash()),
        ?assertEqual(<<"restore_failed">>, maps:get(<<"action">>, lists:last(audit_rows(Dir))))
    end).

%% ---- helpers ----

with_store(Fun) ->
    application:load(mnesia),
    %% unique across runs, not only within one: a counter resets with the
    %% beam, and a directory an earlier run left would be found again
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"),
                        "playlists-maint-" ++ os:getpid() ++ "-" ++ integer_to_list(erlang:unique_integer([positive, monotonic]))),
    ok = file:make_dir(Dir),
    try
        ok = ice_playlists_schema:migrate(Dir),
        ok = ice_playlists_store:clear(),
        %% the module reads <playlists><dir> through the config
        ok = ice_library:set_config(#{port => 0, dir => Dir, roots => [], bind => {127, 0, 0, 1}}),
        Fun(Dir)
    after
        case whereis(ice_playlists_store) of undefined -> ok; _ -> gen_server:stop(ice_playlists_store) end,
        case mnesia:system_info(is_running) of
            yes -> mnesia:stop(), wait_stopped(100);
            no -> ok
        end,
        catch mnesia:delete_schema([node()]),
        %% the trash and any file in it go with the test
        catch rm_rf(filename:join(Dir, "trash")),
        catch file:del_dir(Dir)
    end.

rm_rf(Path) ->
    case filelib:is_dir(Path) of
        true -> [catch rm_rf(filename:join(Path, N)) || N <- filelib:wildcard("*", Path)], catch file:del_dir(Path);
        false -> catch file:delete(Path)
    end.

make_file(Dir, Name) ->
    Path = filename:join(Dir, Name),
    ok = file:write_file(Path, <<"audio">>),
    Path.

%% The audit file, one JSON object per line, in order.
audit_rows(Dir) ->
    case file:read_file(filename:join(Dir, "audit.log")) of
        {ok, Bin} -> [json:decode(L) || L <- binary:split(Bin, <<"\n">>, [global, trim_all])];
        {error, _} -> []
    end.

wait_stopped(0) -> timeout;
wait_stopped(N) ->
    case mnesia:system_info(is_running) of
        no -> no;
        _ -> timer:sleep(20), wait_stopped(N - 1)
    end.
