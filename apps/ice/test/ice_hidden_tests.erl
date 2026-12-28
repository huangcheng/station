%%% A hidden mount, as Icecast's <hidden>: absent from the public status
%%% pages and the JSON stats, still streaming to a listener who knows the
%%% URL, and still listed by the admin API, which authenticates.
-module(ice_hidden_tests).

-include_lib("eunit/include/eunit.hrl").

hidden_test_() ->
    [{timeout, 20, {"a hidden mount is absent from the public pages", fun hidden_absent/0}},
     {timeout, 20, {"a hidden mount still streams, and the admin API lists it", fun hidden_streams/0}},
     {timeout, 20, {"hidden is off unless asked for", fun not_hidden_by_default/0}},
     {timeout, 20, {"a hidden mount that remounts without <hidden> is visible", fun unhidden_on_remount_test/0}}].

hidden_absent() ->
    Ms = [{mount, [{'mount-name', "/secret"}, {hidden, "1"}]}],
    with_station(Ms, fun() ->
        {ok, _} = ice_test_helpers:source(<<"/secret">>, #{}),
        {ok, _} = ice_test_helpers:source(<<"/open">>, #{}),
        %% both mounts attach; only one is visible to the public
        ice_test_helpers:await(fun() -> length(ice_stats:all_sources()) end, 2, 100),
        {ok, Json} = ice_test_helpers:get_body("/status-json.xsl"),
        ?assertNotEqual(nomatch, binary:match(Json, <<"/open">>)),
        ?assertEqual(nomatch, binary:match(Json, <<"/secret">>)),
        {ok, Html} = ice_test_helpers:get_body("/status.xsl"),
        ?assertNotEqual(nomatch, binary:match(Html, <<"/open">>)),
        ?assertEqual(nomatch, binary:match(Html, <<"/secret">>))
    end).

hidden_streams() ->
    Ms = [{mount, [{'mount-name', "/secret"}, {hidden, "1"}]}],
    with_station(Ms, fun() ->
        {ok, S} = ice_test_helpers:source(<<"/secret">>, #{}),
        {ok, L} = ice_test_helpers:listen(<<"/secret">>),
        %% audio reaches the listener who knows the URL: a test-owned
        %% source sends real MP3 frames while the listener reads
        [gen_tcp:send(S, mp3_frames(200)) || _ <- lists:seq(1, 6)],
        Mp3 = collect(L, <<>>, erlang:monotonic_time(millisecond) + 2500),
        ?assert(byte_size(Mp3) > 10000),
        ?assert(has_mp3_frame(Mp3)),
        gen_tcp:close(L),
        %% and the admin API, which authenticates, still lists it while
        %% the source is up
        {ok, R} = ice_test_helpers:request("GET /admin/listmounts",
                                           [ice_test_helpers:basic("admin", "hackme")]),
        ?assertNotEqual(nomatch, binary:match(R, <<"/secret">>)),
        gen_tcp:close(S)
    end).

not_hidden_by_default() ->
    with_station([], fun() ->
        {ok, S} = ice_test_helpers:source(<<"/plain">>, #{}),
        ice_test_helpers:await(fun() -> ice_stats:sources() end, [<<"/plain">>], 100),
        {ok, Json} = ice_test_helpers:get_body("/status-json.xsl"),
        ?assertNotEqual(nomatch, binary:match(Json, <<"/plain">>)),
        gen_tcp:close(S)
    end).

%% ---- helpers ----

%% Valid MPEG-1 Layer III frames: a sync word followed by a header and
%% enough bytes to be a frame. A listener's player only needs the sync.
mp3_frames(N) ->
    Frame = <<255, 251, 144, 0, 0:(48 * 8)>>,
    binary:copy(Frame, N).

has_mp3_frame(<<>>) -> false;
has_mp3_frame(<<255, B, _/binary>>) when B >= 224 -> true;
has_mp3_frame(<<_, Rest/binary>>) -> has_mp3_frame(Rest).

with_station(Mounts, Fun) ->
    ice_test_helpers:with_station([{'source-password', "pw"}, {'admin-password', "hackme"} | Mounts], Fun).

collect(S, Acc, Dead) ->
    case erlang:monotonic_time(millisecond) > Dead of
        true -> Acc;
        false ->
            case gen_tcp:recv(S, 0, 500) of
                {ok, B} -> collect(S, <<Acc/binary, B/binary>>, Dead);
                _ -> Acc
            end
    end.

%% The marker goes with its mount: a mount that goes down and comes back
%% without <hidden> is visible again, not still hidden from before.
hidden_does_not_outlive_the_mount_test() ->
    Ms = [{mount, [{'mount-name', "/s"}, {hidden, "1"}]}],
    with_station(Ms, fun() ->
        {ok, _} = ice_test_helpers:source(<<"/s">>, #{}),
        ice_test_helpers:await(fun() -> ice_stats:hidden(<<"/s">>) end, true, 100),
        ?assertEqual([], ice_stats:sources()),
        %% the mount goes down: the marker must go with it
        ok = ice_stats:source_down(<<"/s">>),
        ?assertNot(ice_stats:hidden(<<"/s">>))
    end).

%% A hidden mount that goes down and comes back without <hidden> is
%% visible the second time: the setting is read at each attach, from the
%% mount's own settings, and the marker of the first attach is gone.
unhidden_on_remount_test() ->
    with_station([{mount, [{'mount-name', "/s"}, {hidden, "1"}]}], fun() ->
        {ok, S1} = ice_test_helpers:source(<<"/s">>, #{}),
        ice_test_helpers:await(fun() -> ice_stats:all_sources() end, [<<"/s">>], 100),
        ?assert(ice_stats:hidden(<<"/s">>)),
        ?assertEqual([], ice_stats:sources()),
        %% the operator takes <hidden> off, and the source reconnects
        {ok, _} = ice_config:load(ice_test_helpers:write_config([{mount, [{'mount-name', "/s"}]}])),
        gen_tcp:close(S1),
        ice_test_helpers:await(fun() -> ice_stats:all_sources() end, [], 2000),
        {ok, S2} = ice_test_helpers:source(<<"/s">>, #{}),
        ice_test_helpers:await(fun() -> ice_stats:sources() end, [<<"/s">>], 100),
        ?assertNot(ice_stats:hidden(<<"/s">>)),
        gen_tcp:close(S2)
    end).

%% A hidden mount is not offered to relay slaves: /admin/streamlist is
%% what a relay master polls, and a hidden mount mirrored to a peer would
%% be public there.
streamlist_omits_hidden_test() ->
    Ms = [{mount, [{'mount-name', "/secret"}, {hidden, "1"}]}],
    with_station(Ms, fun() ->
        {ok, S} = ice_test_helpers:source(<<"/secret">>, #{}),
        ice_test_helpers:await(fun() -> ice_stats:all_sources() end, [<<"/secret">>], 100),
        {ok, List} = ice_test_helpers:request("GET /admin/streamlist.txt",
                                             [ice_test_helpers:basic("admin", "hackme")]),
        ?assertEqual(nomatch, binary:match(List, <<"/secret">>)),
        gen_tcp:close(S)
    end).

%% A mount replicated from a peer carries its settings, so it is hidden
%% on this node too. Without this, a hidden mount would be public on
%% every node but the one the source attached to.
replicated_hidden_mount_is_hidden_here_test() ->
    Ms = [{mount, [{'mount-name', "/mirror"}, {hidden, "1"}]}],
    with_station(Ms, fun() ->
        %% the cluster's path: a source applied from a peer's stats
        ok = ice_stats:apply_source(<<"/mirror">>, [], #{}),
        ice_test_helpers:await(fun() -> ice_stats:all_sources() end, [<<"/mirror">>], 100),
        ?assert(ice_stats:hidden(<<"/mirror">>)),
        ?assertEqual([], ice_stats:sources())
    end).
