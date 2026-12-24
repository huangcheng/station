%%% The station-only <playlists> element: library roots, the API port and
%%% the Mnesia dir, parsed by the extension and committed on config load.
-module(ice_library_tests).

-include_lib("eunit/include/eunit.hrl").

-define(BLOCK,
    "<playlists>"
    "<port>9100</port>"
    "<dir>/var/lib/station/playlists</dir>"
    "<library><root>/foo/xxx</root><root>/bar/xxx</root></library>"
    "</playlists>").

roots_port_and_dir_test() ->
    parse(?BLOCK),
    ?assertEqual(["/foo/xxx", "/bar/xxx"], ice_library:roots()),
    ?assertEqual(9100, ice_library:port()),
    ?assertEqual("/var/lib/station/playlists", ice_library:dir()).

%% No <playlists>: no roots, no port, so the API does not listen and the
%% scanner keeps PLAYOUT_DIR.
no_element_leaves_defaults_test() ->
    parse("<other><x>1</x></other>"),
    ?assertEqual([], ice_library:roots()),
    ?assertEqual(undefined, ice_library:port()).

%% <bind> names the interface the API listens on. Without it the API
%% stays on loopback, so it is reachable only from inside the node; a
%% reverse proxy on another host or container needs it set.
bind_defaults_to_loopback_test() ->
    parse(?BLOCK),
    ?assertEqual({127, 0, 0, 1}, ice_library:bind()),
    parse("<playlists><port>9100</port><bind>0.0.0.0</bind></playlists>"),
    ?assertEqual({0, 0, 0, 0}, ice_library:bind()),
    parse("<playlists><port>9100</port><bind>10.1.2.3</bind></playlists>"),
    ?assertEqual({10, 1, 2, 3}, ice_library:bind()).

%% Two configs in a row: the second replaces the first entirely, so a
%% removed root does not linger.
config_reloaded_replaces_test() ->
    parse(?BLOCK),
    parse("<playlists><port>9200</port><library><root>/only</root></library></playlists>"),
    ?assertEqual(["/only"], ice_library:roots()),
    ?assertEqual(9200, ice_library:port()).

parse(Xml) ->
    {Doc, _} = xmerl_scan:string(Xml, [{space, normalize}]),
    [El] = xmerl_xpath:string("/*[name()='playlists' or name()='other']", Doc),
    ok = ice_playlists_hooks:parse_playlists(El),
    ok = ice_playlists_hooks:config_loaded().
