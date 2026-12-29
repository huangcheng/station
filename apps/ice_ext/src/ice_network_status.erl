%%% A local snapshot. No remote calls on the operator request path.
-module(ice_network_status).
-export([snapshot/0]).

-spec snapshot() -> map().
snapshot() ->
    Local = atom_to_binary(node(), utf8),
    Connected = [atom_to_binary(node(P), utf8) || P <- ice_cluster:peers()],
    Configured = [unicode:characters_to_binary(N) || N <- ice_cluster:configured_nodes()],
    Peers = lists:usort(Connected ++ Configured) -- [Local],
    #{node => Local, edge => ice_edge:status(), removed => ice_peer_policy:removed(),
      peers => [#{node => N, connected => lists:member(N, Connected),
                  configured => lists:member(N, Configured)} || N <- Peers],
      memory_bytes => erlang:memory(total),
      uptime => element(1, erlang:statistics(wall_clock)) div 1000,
      version => case application:get_key(ice_ext, vsn) of
                     {ok, Vsn} -> unicode:characters_to_binary(Vsn);
                     undefined -> null
                 end,
      mounts => [mount(M, P) || {M, P} <- lists:sort(ice_cluster:mounts())]}.

mount(M, P) ->
    Tags = ice_stats:source_tags(M),
    #{mount => M, owner => atom_to_binary(node(P), utf8), hidden => ice_stats:hidden(M),
      listeners => maps:get(<<"listeners">>, Tags, null),
      bytes_sent => maps:get(<<"total_bytes_sent">>, Tags, null),
      peak => maps:get(<<"listener_peak">>, Tags, null)}.
