%%% program's fault cases: an undecodable file is skipped, the server
%%% restarting is survived, and program starting before the server waits.
-module(program_fault_tests).

-include_lib("eunit/include/eunit.hrl").

%% A file ffmpeg cannot read is logged and skipped; the next track plays
%% and the stream never stalls.
undecodable_file_is_skipped() ->
    ice_test_helpers:with_station([{'source-password', "pw"}, {'admin-password', "pw"}], fun() ->
        Dir = program_test_helpers:tmpdir("bad"),
        ok = file:make_dir(filename:join(Dir, "a")),
        ok = file:write_file(filename:join(Dir, "a/0-broken.flac"), <<"not audio at all">>),
        ok = program_test_helpers:make_flac(filename:join(Dir, "a/1-good.flac"), "A", "Good"),
        ok = program_test_helpers:with_program(Dir, fun() ->
            ok = program_test_helpers:await_title(<<"Good">>),
            ?assert(is_process_alive(whereis(program_source))),
            ?assert(is_process_alive(whereis(program_encoder)))
        end)
    end).

%% The server restarting mid-stream: program reconnects and the mount
%% comes back without program being restarted, and the audio does not
%% restart at the top of the track (the encoder is continuous).
server_restart_reconnects() ->
    Dir = program_test_helpers:tmpdir("restart"),
    ok = program_test_helpers:make_flac(filename:join(Dir, "long.flac"), "A", "Long"),
    Port = ice_test_helpers:free_port(),
    ice_test_helpers:with_station_on(Port, [{'source-password', "pw"}, {'admin-password', "pw"}], fun() ->
        ok = program_test_helpers:with_program(Dir, Port, fun() ->
            ok = program_test_helpers:await_title(<<"Long">>),
            ok = ice_test_helpers:restart_station(Port),
            ok = ice_test_helpers:await(fun() -> is_pid(ice_mount:whereis_mount(<<"/program">>)) end, true, 600),
            %% The title is re-announced through /admin/metadata just after
            %% the reconnect, so wait for it rather than reading at once.
            ok = program_test_helpers:await_title(<<"Long">>)
        end)
    end).

%% program started before the server: it keeps retrying and the mount
%% appears when the server does.
started_before_server() ->
    Dir = program_test_helpers:tmpdir("early"),
    ok = program_test_helpers:make_flac(filename:join(Dir, "e.flac"), "A", "Early"),
    Port = ice_test_helpers:free_port(),
    ok = program_test_helpers:with_program(Dir, Port, fun() ->
        timer:sleep(800),
        ice_test_helpers:with_station_on(Port, [{'source-password', "pw"}, {'admin-password', "pw"}], fun() ->
            ok = ice_test_helpers:await(fun() -> is_pid(ice_mount:whereis_mount(<<"/program">>)) end, true, 800),
            %% The title follows the first decoder, just after the mount.
            ok = program_test_helpers:await_title(<<"Early">>)
        end)
    end).

%% A zip member whose extraction fails (the cache directory is not
%% writable) makes the decoder fail to start; the queue logs and goes on
%% to the next track instead of crashing. It crashed in production and
%% took the whole program app down with it.
unreadable_zip_member_is_skipped() ->
    ice_test_helpers:with_station([{'source-password', "pw"}, {'admin-password', "pw"}], fun() ->
        Dir = program_test_helpers:tmpdir("badzip"),
        ok = program_test_helpers:make_zip(filename:join(Dir, "a/album.zip"),
                                           [{"one.flac", "Artist", "One"}]),
        ok = program_test_helpers:make_flac(filename:join(Dir, "b.flac"), "A", "Good"),
        %% program's zip cache is $TMPDIR/program-cache; point TMPDIR at a
        %% directory that cannot be written so extraction fails with eacces.
        Bad = filename:join(program_test_helpers:tmpdir("ro"), "ro"),
        ok = file:make_dir(Bad),
        ok = file:change_mode(Bad, 8#500),
        Old = os:getenv("TMPDIR"),
        true = os:putenv("TMPDIR", filename:join(Bad, "nope")),
        try
            ok = program_test_helpers:with_program(Dir, fun() ->
                ok = program_test_helpers:await_title(<<"Good">>),
                ?assert(is_process_alive(whereis(program_queue))),
                ?assert(is_process_alive(whereis(program_source)))
            end)
        after
            os:putenv("TMPDIR", Old)
        end
    end).

fault_test_() ->
    [{timeout, 60, {"undecodable file is skipped", fun undecodable_file_is_skipped/0}},
     {timeout, 60, {"server restart reconnects", fun server_restart_reconnects/0}},
     {timeout, 60, {"started before the server", fun started_before_server/0}},
     {timeout, 60, {"an unreadable zip member is skipped", fun unreadable_zip_member_is_skipped/0}}].
