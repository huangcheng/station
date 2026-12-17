%%% Counters and the <icestats> tree.
-module(ice_stats_tests).

-include_lib("eunit/include/eunit.hrl").

icestats_test() ->
    ice_test_helpers:with_station([], fun() ->
        ok = ice_stats:bump(connections),
        ok = ice_stats:source_up(<<"/a">>, #{<<"server_name">> => <<"A">>, <<"user_agent">> => <<"butt">>}),
        Xml = iolist_to_binary(ice_stats:icestats()),
        ?assertNotEqual(nomatch, binary:match(Xml, <<"<connections>1</connections>">>)),
        ?assertNotEqual(nomatch, binary:match(Xml, <<"<source mount=\"/a\">">>)),
        ?assertNotEqual(nomatch, binary:match(Xml, <<"<server_name>A</server_name>">>)),
        ?assertNotEqual(nomatch, binary:match(Xml, <<"<listenurl>http://radio.example.com">>)),
        ?assertNotEqual(nomatch, binary:match(Xml, <<"/a</listenurl>">>))
    end).

general_counters_test() ->
    ice_test_helpers:with_station([], fun() ->
        ok = ice_stats:bump(client_connections),
        ok = ice_stats:bump(listener_connections, 3),
        Xml = iolist_to_binary(ice_stats:icestats()),
        ?assertNotEqual(nomatch, binary:match(Xml, <<"<client_connections>1</client_connections>">>)),
        ?assertNotEqual(nomatch, binary:match(Xml, <<"<listener_connections>3</listener_connections>">>)),
        ?assertNotEqual(nomatch, binary:match(Xml, <<"<host>radio.example.com</host>">>)),
        ?assertNotEqual(nomatch, binary:match(Xml, <<"<location>Earth</location>">>)),
        ?assertNotEqual(nomatch, binary:match(Xml, <<"<server_start_iso8601>">>)),
        ?assertNotEqual(nomatch, binary:match(Xml, <<"<server_id>Icecast 2.4.1</server_id>">>)),
        ?assertNotEqual(nomatch, binary:match(Xml, <<"<sources>0</sources>">>))
    end).

source_stats_test() ->
    ice_test_helpers:with_station([], fun() ->
        ok = ice_stats:source_up(<<"/a">>, #{<<"server_type">> => <<"audio/mpeg">>}),
        ok = ice_stats:source_set(<<"/a">>, <<"title">>, <<"Song">>),
        ok = ice_stats:bump({listeners, <<"/a">>}),
        ok = ice_stats:bump({listeners, <<"/a">>}),
        ok = ice_stats:bump({bytes_read, <<"/a">>}, 100),
        ok = ice_stats:bump({bytes_sent, <<"/a">>}, 50),
        ?assertEqual(<<"Song">>, ice_stats:get({source, <<"/a">>}, <<"title">>)),
        Xml = iolist_to_binary(ice_stats:icestats()),
        ?assertNotEqual(nomatch, binary:match(Xml, <<"<title>Song</title>">>)),
        ?assertNotEqual(nomatch, binary:match(Xml, <<"<listeners>2</listeners>">>)),
        ?assertNotEqual(nomatch, binary:match(Xml, <<"<listener_peak>2</listener_peak>">>)),
        ?assertNotEqual(nomatch, binary:match(Xml, <<"<total_bytes_read>100</total_bytes_read>">>)),
        ?assertNotEqual(nomatch, binary:match(Xml, <<"<total_bytes_sent>50</total_bytes_sent>">>)),
        ?assertNotEqual(nomatch, binary:match(Xml, <<"<stream_start_iso8601>">>)),
        ?assertNotEqual(nomatch, binary:match(Xml, <<"<max_listeners>unlimited</max_listeners>">>)),
        ok = ice_stats:source_down(<<"/a">>),
        ?assertEqual(nomatch, binary:match(iolist_to_binary(ice_stats:icestats()), <<"<source ">>)),
        %% sources is live; source_client_connections is cumulative.
        ?assertEqual(0, ice_stats:get(sources)),
        ?assertEqual(1, ice_stats:get(source_client_connections))
    end).

per_source_counters_reset_test() ->
    ice_test_helpers:with_station([], fun() ->
        ok = ice_stats:source_up(<<"/a">>, #{}),
        ok = ice_stats:bump({bytes_read, <<"/a">>}, 10),
        ok = ice_stats:source_down(<<"/a">>),
        ok = ice_stats:source_up(<<"/a">>, #{}),
        ?assertEqual(0, ice_stats:get({bytes_read, <<"/a">>})),
        ?assertEqual(2, ice_stats:get(source_client_connections))
    end).

%% A source controls its ice-* header names. Unknown names must not create
%% atoms or inject XML; they are rendered with a sanitised tag.
hostile_header_names_test() ->
    ice_test_helpers:with_station([], fun() ->
        Before = erlang:system_info(atom_count),
        ok = ice_stats:source_up(<<"/evil\">">>, #{<<"ice-<script>alert(1)</script>">> => <<"x">>}),
        Xml = iolist_to_binary(ice_stats:icestats()),
        ?assertEqual(nomatch, binary:match(Xml, <<"<script>">>)),
        ?assertEqual(nomatch, binary:match(Xml, <<"<source mount=\"/evil\">">>)),
        ?assertNotEqual(nomatch, binary:match(Xml, <<"<source mount=\"/evil&quot;&gt;">>)),
        %% Many distinct hostile names must not grow the atom table.
        [ok = ice_stats:source_set(<<"/evil\">">>, <<"ice-h", (integer_to_binary(N))/binary>>, <<"x">>)
         || N <- lists:seq(1, 2000)],
        After = erlang:system_info(atom_count),
        ?assert(After - Before < 100)
    end).
