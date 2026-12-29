%%%-------------------------------------------------------------------
%% @doc The playlists API, on its own port. Never on the Icecast port:
%% the core has no hook for an extra HTTP path, and this surface is not
%% Icecast. Auth is the station's admin password as a Bearer token,
%% checked before anything touches the store.
%%
%% One process per connection. The core's ice_http reads the head (and
%% any body bytes that came with it); the rest of the body is read by
%% Content-Length.
%% @end
%%%-------------------------------------------------------------------
-module(ice_playlists_api).

-behaviour(gen_server).

-export([start_link/0, port/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(TABLE, ?MODULE).
-define(NAME_RE, "^[a-z0-9-]{1,32}$").
-define(HEAD_TIMEOUT, 5000).

-include("ice_playlists.hrl").

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

%% The port the API bound; 0 was requested in tests.
-spec port() -> inet:port_number().
port() ->
    ets:lookup_element(?TABLE, port, 2).

init([]) ->
    Port = case ice_library:port() of
        undefined -> 0;
        P -> P
    end,
    case gen_tcp:listen(Port, [binary, {packet, raw}, {active, false}, {ip, ice_library:bind()},
                                  {reuseaddr, true}, {backlog, 16}]) of
        {ok, L} ->
            {ok, Bound} = inet:port(L),
            case ets:info(?TABLE) of
                undefined -> ets:new(?TABLE, [named_table, public, set, {read_concurrency, true}]);
                _ -> ok
            end,
            ets:insert(?TABLE, {port, Bound}),
            Self = self(),
            Pid = spawn_link(fun() -> accept(L, Self) end),
            {ok, #{listen => L, acceptor => Pid}};
        {error, Reason} ->
            {stop, {api_listen_failed, Reason}}
    end.

handle_call(_Request, _From, S) -> {reply, ok, S}.
handle_cast(_Msg, S) -> {noreply, S}.

handle_info({'EXIT', Pid, _}, #{acceptor := Pid} = S) -> {stop, acceptor_exited, S};
handle_info(_Info, S) -> {noreply, S}.

terminate(_Reason, #{listen := L}) -> gen_tcp:close(L), ok.

code_change(_OldVsn, S, _Extra) -> {ok, S}.

accept(L, Parent) ->
    case gen_tcp:accept(L) of
        {ok, S} ->
            spawn(fun() -> serve(S) end),
            accept(L, Parent);
        {error, closed} -> ok;
        {error, _} -> accept(L, Parent)
    end.

%% ------------------------------------------------------------------
%% One connection
%% ------------------------------------------------------------------

serve(S) ->
    case ice_http:read_request(S, ?HEAD_TIMEOUT) of
        {ok, #{method := Method, path := Path, headers := Headers, body := Got}} ->
            Length = case ice_http:header(Headers, <<"content-length">>) of
                undefined -> 0;
                V -> binary_to_integer(string:trim(V))
            end,
            Body = read_body(S, Got, Length),
            reply(S, route(#{method => Method, path => Path, headers => Headers, body => Body}));
        {error, _} ->
            reply(S, {400, err(bad_request, <<"unparseable request">>)})
    end,
    gen_tcp:close(S).

%% The core's head reader hands over whatever body bytes arrived with the
%% head; the rest is read by length, in raw mode as the reader left it.
read_body(_S, Got, Length) when byte_size(Got) >= Length -> Got;
read_body(S, Got, Length) ->
    case ice_http:recv(S, Length - byte_size(Got), ?HEAD_TIMEOUT) of
        {ok, More} -> <<Got/binary, More/binary>>;
        _ -> Got
    end.


%% ------------------------------------------------------------------
%% Routing. Authorisation comes first on every path.
%% ------------------------------------------------------------------

route(#{path := Path} = Req) ->
    case authorised(Req) of
        false -> {401, err(unauthorized, <<"Bearer token must be the admin password">>)};
        true -> dispatch(Req, split(Path))
    end;
route(_) -> {400, err(bad_request, <<"unparseable request">>)}.

split(Path) ->
    [RawPath | Query] = binary:split(Path, <<"?">>),
    {segments(RawPath), parse_query(Query)}.

segments(<<"/">>) -> [];
segments(<<"/", Rest/binary>>) -> [S || S <- binary:split(Rest, <<"/">>, [global]), S =/= <<>>];
segments(_) -> [].

parse_query([]) -> #{};
parse_query([Q]) ->
    maps:from_list([{K, V} || {K, V} <- ice_http:parse_query(Q)]).

authorised(#{headers := Headers}) ->
    Expected = unicode:characters_to_binary(maps:get(admin_password, ice_config:get(auth), "")),
    case ice_http:header(Headers, <<"authorization">>) of
        <<"Bearer ", Token/binary>> -> Token =:= Expected andalso Expected =/= <<>>;
        _ -> false
    end.

dispatch(#{method := <<"GET">>}, {[<<"network">>], _}) -> {200, ice_network_status:snapshot()};
dispatch(#{method := <<"PUT">>, body := Body}, {[<<"network">>, <<"membership">>], _}) ->
    case decode(Body) of
        {ok, #{<<"node">> := Name, <<"removed">> := Flag}} when is_boolean(Flag) ->
            case ice_cluster:set_removed(Name, Flag) of
                ok -> {200, #{node => Name, removed => Flag}};
                {error, invalid_node} -> {400, err(bad_request, <<"Invalid or local node">>)};
                {error, _} -> {500, err(storage, <<"Cannot save peer policy">>)}
            end;
        _ -> {400, err(bad_request, <<"Expected node and removed flag">>)}
    end;
dispatch(#{method := <<"PUT">>, body := Body}, {[<<"network">>, <<"lease">>], _}) ->
    case {ice_edge:status(), decode(Body)} of
        {null, _} -> {409, err(unmanaged, <<"Managed edge mode is off">>)};
        {#{role := origin}, {ok, #{<<"mode">> := <<"draining">>}}} ->
            {409, err(origin, <<"An origin has no local listeners to drain">>)};
        {_, {ok, #{<<"mode">> := <<"active">>} = Lease}} -> grant(active, Lease);
        {_, {ok, #{<<"mode">> := <<"draining">>} = Lease}} -> grant(draining, Lease);
        {_, {ok, #{<<"mode">> := <<"isolated">>} = Lease}} -> grant(isolated, Lease);
        _ -> {400, err(bad_request, <<"Invalid lease mode">>)}
    end;
dispatch(Req, {[<<"playlists">>], _}) -> playlists(Req);
%% "preview" is a verb, not a playlist's name: it must match before the
%% playlists/Name clause, or a preview is a 405.
dispatch(#{method := <<"POST">>, body := Body}, {[<<"playlists">>, <<"preview">>], _}) -> preview(Body);
dispatch(#{method := M, body := Body}, {[<<"playlists">>, Name], _}) -> playlist(M, Name, Body);
dispatch(#{method := <<"POST">>}, {[<<"playlists">>, Name, <<"skip">>], _}) -> skip(Name);
dispatch(_Req, {[<<"playlists">>, _Name, <<"skip">>], _}) -> {405, err(method_not_allowed, <<"use POST">>)};
dispatch(Req, {[<<"library">>, <<"roots">>], _}) -> library_roots(Req);
dispatch(#{method := <<"DELETE">>}, {[<<"library">>, <<"tracks">>, Ref], _}) ->
    delete_track(binary_to_list(ice_http:urldecode(Ref)));
%% only a request for one track's path is refused here; the bare
%% /library/tracks is the search, handled by library/2 below
dispatch(_Req, {[<<"library">>, <<"tracks">>, _Ref], _}) -> {405, err(method_not_allowed, <<"use DELETE">>)};
dispatch(#{method := <<"GET">>}, {[<<"trash">>], _}) -> {200, trash_json()};
dispatch(#{method := <<"POST">>}, {[<<"trash">>], _}) -> empty_trash();
dispatch(#{method := <<"POST">>}, {[<<"trash">>, Id, <<"restore">>], _}) -> restore(Id);
dispatch(_Req, {[<<"trash">> | _], _}) -> {405, err(method_not_allowed, <<"use GET or POST">>)};
dispatch(#{method := <<"GET">>}, {[<<"logs">>], Query}) -> logs(Query);
dispatch(#{method := <<"GET">>}, {[<<"audit">>], Query}) -> audit_trail(Query);
dispatch(_Req, {[<<"library">>, What], Query}) -> library(What, Query);
dispatch(_Req, {_Path, _}) -> {404, err(not_found, <<"no such route">>)}.

grant(Mode, #{<<"removed">> := Names}) ->
    case ice_cluster:sync_removed(Names) of
        ok -> {200, ice_edge:grant(Mode)};
        {error, _} -> {409, err(policy, <<"Could not apply fleet policy">>)}
    end;
grant(Mode, _) -> {200, ice_edge:grant(Mode)}.

playlists(#{method := <<"GET">>}) ->
    {200, [present(P) || P <- ice_playlists_store:list()]};
playlists(#{method := <<"POST">>, body := Body}) ->
    case decode(Body) of
        {ok, #{<<"name">> := Name} = J} ->
            case valid_name(Name) of
                true ->
                    case ice_playlists_store:create(binary_to_list(Name), order(J), entries(J)) of
                        {ok, P} -> {201, present(P)};
                        {error, exists} -> {409, err(exists, <<"a playlist of that name exists">>)};
                        {error, {invalid_entry, E}} -> {400, err(invalid_entry, describe_entry(E))}
                    end;
                false -> {400, err(invalid_name, <<"name must match ", (list_to_binary(?NAME_RE))/binary>>)}
            end;
        {ok, _} -> {400, err(invalid_name, <<"name is required">>)};
        {error, bad_json} -> {400, err(bad_json, <<"body is not JSON">>)}
    end;
playlists(_) -> {405, err(method_not_allowed, <<"use GET or POST">>)}.

playlist(<<"GET">>, Name, _) -> one(Name, fun(P) -> {200, present(P)} end);
playlist(<<"PUT">>, Name, Body) ->
    case ice_playlists_store:get(binary_to_list(Name)) of
        {error, not_found} -> {404, err(not_found, <<"no such playlist">>)};
        {ok, _} ->
            case decode(Body) of
                {ok, J} ->
                    case ice_playlists_store:replace(binary_to_list(Name), order(J), entries(J)) of
                        ok -> one(Name, fun(P) -> {200, present(P)} end);
                        {error, {invalid_entry, E}} -> {400, err(invalid_entry, describe_entry(E))}
                    end;
                {error, bad_json} -> {400, err(bad_json, <<"body is not JSON">>)}
            end
    end;
playlist(<<"DELETE">>, Name, _) ->
    case ice_playlists_store:delete(binary_to_list(Name)) of
        ok -> {204, #{}};
        {error, not_found} -> {404, err(not_found, <<"no such playlist">>)}
    end;
playlist(_, _, _) -> {405, err(method_not_allowed, <<"use GET, PUT or DELETE">>)}.

%% The compose page's preview: a draft's selectors, resolved to a count
%% and a sample. Nothing is saved, and the bridge is never asked.
-spec preview(binary()) -> {integer(), map() | list()}.
preview(Body) ->
    case decode(Body) of
        {ok, J} ->
            Entries = entries(J),
            case ice_playlists_store:valid(Entries) of
                ok ->
                    Tracks = ice_playlists_resolve:tracks(Entries, order(J)),
                    {200, #{<<"tracks">> => length(Tracks),
                            <<"sample">> => [track_json(T) || T <- lists:sublist(Tracks, 5)]}};
                {error, {invalid_entry, E}} -> {400, err(invalid_entry, describe_entry(E))}
            end;
        {error, bad_json} -> {400, err(bad_json, <<"body is not JSON">>)}
    end.

%% Skip the playlist's current track: the console's action. The track
%% is read from the bridge by the now-playing message, then the bridge is
%% asked to stop it, by message; ice_ext never calls into playout.
-spec skip(binary()) -> {integer(), map() | list()}.
skip(Name) ->
    case ice_playlists_store:get(binary_to_list(Name)) of
        {ok, _} ->
            %% The ref must reach the bridge as the queue holds it, not as
            %% JSON's binary turned back into a list of bytes: the two are
            %% different lists for a non-ASCII path, and a consumer that
            %% compares them by identity would refuse the skip.
            Now = now_playing(binary_to_list(Name)),
            Ref = case Now of #{<<"ref">> := R} -> R; _ -> undefined end,
            case whereis(playout_instances) of
                undefined -> ok;
                Pid when Ref =/= undefined ->
                    Ref0 = make_ref(),
                    Pid ! {skip_track, self(), Ref, Ref0},
                    receive {skip_track, Ref0, ok} -> ok after 2000 -> ok end;
                _ -> ok
            end,
            {204, #{}};
        _ ->
            {404, err(not_found, <<"no such playlist">>)}
    end.

one(Name, Fun) ->
    case ice_playlists_store:get(binary_to_list(Name)) of
        {ok, P} -> Fun(P);
        {error, not_found} -> {404, err(not_found, <<"no such playlist">>)}
    end.

%% The library's roots: read, or replaced wholesale. A root that is not
%% an existing directory is refused, and the roots in force stay.
library_roots(#{method := <<"GET">>}) ->
    {200, roots_json(ice_playlists_store:roots())};
library_roots(#{method := <<"PUT">>, body := Body}) ->
    case decode(Body) of
        {ok, #{<<"roots">> := Roots}} when is_list(Roots) ->
            case [R || R <- Roots, not valid_root(R)] of
                [] -> ok = ice_playlists_store:set_roots([binary_to_list(R) || R <- Roots]),
                      {200, roots_json(ice_playlists_store:roots())};
                [Bad | _] -> {400, err(invalid_root, Bad)}
            end;
        {ok, _} -> {400, err(invalid_roots, <<"roots must be a list of paths">>)};
        {error, bad_json} -> {400, err(bad_json, <<"body is not JSON">>)}
    end;
library_roots(_) -> {405, err(method_not_allowed, <<"use GET or PUT">>)}.

valid_root(R) when is_binary(R) -> filelib:is_dir(binary_to_list(R));
valid_root(_) -> false.

roots_json({ok, Roots}) -> #{<<"roots">> => [bin(R) || R <- Roots]}.

library(<<"problems">>, _) ->
    {200, [#{<<"ref">> => bin(R), <<"reason">> => Reason, <<"at">> => At}
           || #{ref := R, reason := Reason, at := At} <- ice_playlists_store:problems()]};
library(<<"genres">>, _) -> {200, distinct(#track.genre)};
library(<<"artists">>, _) -> {200, distinct(#track.artist)};
library(<<"albums">>, _) -> {200, distinct(#track.album)};
library(<<"tracks">>, Query) ->
    Q = string:lowercase(maps:get(<<"q">>, Query, <<>>)),
    Hits = [T || #track{} = T <- ice_playlists_store:tracks(), matches(T, Q)],
    {200, [track_json(T) || T <- Hits]};
library(_, _) -> {404, err(<<"not_found">>, <<"no such library view">>)}.

%% A file, deleted by the station: stopped if playing, moved to the
%% trash, audited. The station does it; this only asks.
delete_track(Ref) ->
    case ice_maintenance:delete(Ref) of
        {ok, #{id := Id, path := Path}} ->
            {200, #{<<"id">> => Id, <<"path">> => bin(Path)}};
        {error, not_found} -> {404, err(not_found, <<"no such track">>)};
        {error, {zip_member, Archive}} ->
            {409, err(zip_member, [<<"one member cannot leave its archive: ">>, bin(Archive)])};
        {error, {storage, Reason}} ->
            {507, err(storage, iolist_to_binary(io_lib:format("~w", [Reason])))}
    end.

trash_json() ->
    {ok, Rows} = ice_playlists_store:trash(),
    [#{<<"id">> => Id, <<"ref">> => bin(Ref), <<"at">> => At}
     || #trashed_file{id = Id, ref = Ref, at = At} <- Rows].

empty_trash() ->
    {ok, _} = ice_maintenance:empty_trash(),
    {204, #{}}.

restore(Id) ->
    case ice_maintenance:restore(Id) of
        ok -> {204, #{}};
        {error, not_found} -> {404, err(not_found, <<"no such file in the trash">>)};
        {error, {storage, Reason}} ->
            {507, err(storage, iolist_to_binary(io_lib:format("~w", [Reason])))}
    end.

%% The station's error log, newest first. The file is where the
%% station's config puts it; the access log, which holds listener
%% addresses, is never served. An absent file is an empty list.
logs(Query) ->
    Path = filename:join(maps:get(logdir, ice_config:get(paths), "."),
                         maps:get(errorlog, ice_config:get(logging), "error.log")),
    {200, rows(ice_log_tail:read(Path, tail_query(Query)))}.

%% The audit trail, newest first: one JSON object per line.
audit_trail(Query) ->
    Path = ice_maintenance:audit_file(),
    Lines = ice_log_tail:read(Path, tail_query(Query)),
    {200, [json:decode(maps:get(text, R)) || R <- Lines]}.

%% The log reader's query, from the request's.
tail_query(Query) ->
    #{q => maps:get(<<"q">>, Query, <<>>),
      level => string:uppercase(maps:get(<<"level">>, Query, <<>>)),
      limit => limit_of(maps:get(<<"limit">>, Query, <<"200">>))}.

limit_of(Bin) ->
    try binary_to_integer(Bin)
    catch _:_ -> 200
    end.

rows(Lines) ->
    [#{<<"text">> => maps:get(text, R), <<"level">> => maps:get(level, R), <<"at">> => maps:get(at, R)}
     || R <- Lines].


%% ------------------------------------------------------------------
%% JSON
%% ------------------------------------------------------------------

decode(<<>>) -> {ok, #{}};
decode(Body) ->
    try {ok, json:decode(Body)}
    catch _:_ -> {error, bad_json}
    end.

order(J) -> case maps:get(<<"order">>, J, <<"sorted">>) of
                <<"sorted">> -> sorted;
                <<"shuffle">> -> shuffle;
                _ -> sorted
              end.

entries(J) ->
    [{binary_to_atom(maps:get(<<"type">>, E, <<>>), utf8), binary_to_list(maps:get(<<"value">>, E, <<>>))}
     || E <- maps:get(<<"entries">>, J, []), is_map(E)].

present(#playlist{name = N, order = O}) ->
    Entries = ice_playlists_store:entries(N),
    Resolved = length(ice_playlists_store:resolve(N)),
    Mount = "/" ++ N,
    #{<<"name">> => bin(N), <<"mount">> => bin(Mount),
      <<"order">> => atom_to_binary(O, utf8),
      <<"entries">> => [#{<<"type">> => atom_to_binary(T, utf8), <<"value">> => bin(V)} || {T, V} <- Entries],
      <<"tracks">> => Resolved,
      <<"status">> => status(Resolved, mount_playing(Mount)),
      <<"listeners">> => listeners(Mount),
      <<"now">> => now_playing(N)}.

%% The core's stats answer both, and answer 0 and false when the stats
%% table does not exist: the API can be running without the station, as
%% it is in its own tests, and a missing table must not fail the read.
-define(STATS, ice_stats).
listeners(Mount) ->
    case ets:info(?STATS) of
        undefined -> 0;
        _ -> ice_stats:get({listeners, list_to_binary(Mount)})
    end.

mount_playing(Mount) ->
    case ets:info(?STATS) of
        undefined -> false;
        _ -> lists:member(list_to_binary(Mount), ice_stats:sources())
    end.

%% empty: nothing selected. stopped: tracks, but no source holds the
%% mount (the instance has not connected, or was stopped). playing: a
%% source holds it.
status(0, _) -> <<"empty">>;
status(_, true) -> <<"playing">>;
status(_, false) -> <<"stopped">>.

%% The current track, asked of playout's bridge by message: ice_ext does
%% not call into playout. null when the bridge is not running, when the
%% playlist has no instance, or when nothing plays.
-spec now_playing(string()) -> null | map().
now_playing(Name) ->
    case whereis(playout_instances) of
        undefined -> null;
        Pid ->
            Ref = make_ref(),
            Pid ! {now, self(), Name, Ref},
            receive
                {now, Ref, none} -> null;
                {now, Ref, #{ref := R, title := T} = Now} ->
                    #{<<"ref">> => bin(R), <<"title">> => text(T),
                      <<"artist">> => text(maps:get(artist, Now, undefined)),
                      <<"since_ms">> => maps:get(since_ms, Now, 0)}
            %% short: the answer is a local message round trip, and a
            %% listing waits once per playlist. A bridge that is up but
            %% busy must not hold the console's poll.
            after 100 -> null
            end
    end.

track_json(#track{ref = R, title = T, artist = A, album = B, genre = G, track_no = N}) ->
    #{<<"ref">> => bin(R), <<"title">> => text(T), <<"artist">> => text(A),
      <<"album">> => text(B), <<"genre">> => text(G), <<"track_no">> => N}.

text(undefined) -> null;
text(S) -> bin(S).

%% A string from the library or the operator as UTF-8. list_to_binary
%% takes bytes 0-255 only, and raised on a title in Chinese, which is a
%% list of codepoints; this takes either.
bin(S) when is_binary(S) -> S;
bin(S) -> unicode:characters_to_binary(S).

distinct(Index) ->
    Values = [normal(element(Index, T)) || T <- ice_playlists_store:tracks(),
                                               element(Index, T) =/= undefined, element(Index, T) =/= ""],
    lists:usort(Values).

normal(S) -> unicode:characters_to_binary(string:lowercase(string:trim(S))).

matches(#track{title = T, artist = A, album = B}, Q) ->
    Q =:= <<>> orelse lists:any(fun(S) -> contains(S, Q) end, [T, A, B]).

contains(undefined, _) -> false;
contains(S, Q) -> binary:match(string:lowercase(unicode:characters_to_binary(S)), Q) =/= nomatch.

valid_name(Name) when is_binary(Name) ->
    re:run(Name, ?NAME_RE, [{capture, none}]) =:= match;
valid_name(_) -> false.

describe_entry({T, V}) ->
    unicode:characters_to_binary(io_lib:format("entry {~p, ~p} is not a known selector", [T, V])).

err(Code, Msg) -> #{<<"error">> => atom_to_binary(Code, utf8), <<"message">> => Msg}.

%% ------------------------------------------------------------------
%% Reply
%% ------------------------------------------------------------------

reply(S, {Status, Json}) ->
    Body = case Status of
        204 -> <<>>;
        _ -> iolist_to_binary(json:encode(Json))
    end,
    ok = gen_tcp:send(S, ["HTTP/1.1 ", status_line(Status), "\r\n",
                          "Content-Type: application/json\r\n",
                          "Content-Length: ", integer_to_list(byte_size(Body)), "\r\n",
                          "Connection: close\r\n\r\n", Body]).

status_line(200) -> <<"200 OK">>;
status_line(201) -> <<"201 Created">>;
status_line(204) -> <<"204 No Content">>;
status_line(400) -> <<"400 Bad Request">>;
status_line(401) -> <<"401 Unauthorized">>;
status_line(404) -> <<"404 Not Found">>;
status_line(405) -> <<"405 Method Not Allowed">>;
status_line(409) -> <<"409 Conflict">>.
