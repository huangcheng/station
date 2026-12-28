%%% The library index, written from the scanner's catalog. playout's
%%% track maps are turned into the store's track records: the boundary
%%% between the two apps, where one shape becomes the other.
-module(ice_library_index_tests).

-include_lib("eunit/include/eunit.hrl").
-include("ice_playlists.hrl").

%% A test boots the scanner and Mnesia; it gets well over eunit's
%% default five seconds, and each runs once, named here.
index_test_() ->
    [{timeout, 30, {"from the scanner's maps to the index's records", fun from_scan/0}},
     {timeout, 30, {"each catalog replaces the index", fun catalog_replaces_the_index/0}}].

%% A file with every tag, a zip member with none: both become records,
%% each field from the map's own key.
from_scan() ->
    Catalog = [#{ref => "/lib/a/01.flac", title => "One", kind => file, artist => "HOYO-MiX",
                 album => "/lib/a", album_tag => "Album A", name => "01.flac",
                 genre => "Soundtrack", track_no => 1},
               #{ref => "zip:/lib/z.zip!x/02.flac", title => "Two", kind => zip_member,
                 album => "/lib/z.zip", name => "x/02.flac"}],
    ?assertEqual([#track{ref = "/lib/a/01.flac", title = "One", artist = "HOYO-MiX", album = "Album A",
                        genre = "Soundtrack", track_no = 1, kind = file},
                  #track{ref = "zip:/lib/z.zip!x/02.flac", title = "Two", kind = zip_member}],
                 ice_library_index:from_scan(Catalog)).

%% The catalog arrives as a message from the scanner, and each one
%% replaces the index wholesale: a file removed from the library must go.
catalog_replaces_the_index() ->
    %% The catalog is what the scanner publishes to its subscribers; the
    %% index is one. Delivered as the scanner delivers it.
    with_index(fun() ->
        ice_library_index ! {catalog, [#{ref => "/lib/one.flac", title => "One", kind => file}]},
        ok = ice_test_helpers:await(fun() -> [R || #track{ref = R} <- ice_playlists_store:tracks()] end,
                                    ["/lib/one.flac"], 100),
        ice_library_index ! {catalog, [#{ref => "/lib/two.flac", title => "Two", kind => file}]},
        ok = ice_test_helpers:await(fun() -> [R || #track{ref = R} <- ice_playlists_store:tracks()] end,
                                    ["/lib/two.flac"], 100)
    end).

%% ---- helpers ----

with_index(Fun) ->
    application:load(mnesia),
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"), "playlists-idx-" ++ os:getpid() ++ "-" ++ integer_to_list(erlang:unique_integer([positive, monotonic]))),
    {ok, _} = playout_scanner:start_link(),
    try
        ok = ice_playlists_schema:migrate(Dir),
        ok = ice_playlists_store:clear(),
        {ok, _} = ice_library_index:start_link(),
        Fun()
    after
        case whereis(ice_library_index) of undefined -> ok; _ -> gen_server:stop(ice_library_index) end,
        case whereis(playout_scanner) of undefined -> ok; _ -> gen_server:stop(playout_scanner) end,
        case mnesia:system_info(is_running) of
            yes -> mnesia:stop(), wait_stopped(100);
            no -> ok
        end,
        %% whatever the state, the directory goes with the test
        catch mnesia:delete_schema([node()]),
        catch file:del_dir(Dir)
    end.

wait_stopped(0) -> timeout;
wait_stopped(N) ->
    case mnesia:system_info(is_running) of
        no -> no;
        _ -> timer:sleep(20), wait_stopped(N - 1)
    end.
