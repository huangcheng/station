%%% Every gen_server implements code_change/3: AGENTS.md's hot-upgrade
%%% promise. A module whose source says behaviour(gen_server) must export
%%% it (identity here: no record state changed shape).
-module(ice_code_change_tests).

-include_lib("eunit/include/eunit.hrl").

every_gen_server_has_code_change_test() ->
    Missing = [M || M <- gen_servers(), not exports_code_change(M)],
    ?assertEqual([], Missing).

exports_code_change(M) ->
    %% function_exported/3 only sees loaded modules.
    _ = code:ensure_loaded(M),
    erlang:function_exported(M, code_change, 3).

gen_servers() ->
    [list_to_atom(filename:basename(F, ".erl"))
     || F <- filelib:wildcard("apps/*/src/*.erl"),
        {ok, B} <- [file:read_file(F)],
        binary:match(B, <<"behaviour(gen_server)">>) =/= nomatch].
