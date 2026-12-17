%%%-------------------------------------------------------------------
%% @doc Web and listener-side request handling. Task 5 only needs the 404
%% path; Task 6 adds stream serving and Plan 3 the status/admin pages.
%% @end
%%%-------------------------------------------------------------------
-module(ice_web).

-export([handle/5]).

%% Handle a GET or HEAD request.
-spec handle(ice_http:socket(), binary(), binary(), [{binary(), binary()}], binary()) -> ok.
handle(Socket, _Method, Path, _Headers, _Peer) ->
    {P, _} = binary:split(Path, <<"?">>),
    ice_http:respond(Socket, <<"404 Not Found">>, [{<<"Content-Type">>, <<"text/plain">>}],
                     <<"No such mountpoint.\n">>).
