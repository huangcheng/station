%%% The station-only <cluster> element is parsed by the extension, not by
%%% the Icecast core: the core knows no such element exists.
-module(ice_cluster_config_tests).

-include_lib("eunit/include/eunit.hrl").

cluster_config_test() ->
    %% Config elements come from loaded applications; load the extension
    %% so ice_hooks asks it for <cluster>.
    application:load(ice_ext),
    Path = ice_test_helpers:write_config([{cluster, [{node, "b.radio.example.com"}, {node, "c.radio.example.com"}]}]),
    {ok, _} = ice_config:load(Path),
    ?assertEqual(["b.radio.example.com", "c.radio.example.com"], ice_cluster:configured_nodes()).

no_cluster_config_test() ->
    application:load(ice_ext),
    Path = ice_test_helpers:write_config([]),
    {ok, _} = ice_config:load(Path),
    ?assertEqual([], ice_cluster:configured_nodes()).
