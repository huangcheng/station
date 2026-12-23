%%%-------------------------------------------------------------------
%% @doc The control API: loopback-only HTTP, JSON in and out.
%%   GET  /now    what is playing
%%   GET  /queue  what is next
%%   POST /skip   end the current track now
%% No authentication: it controls a source client, not the server, and
%% it listens on 127.0.0.1 only.
%% @end
%%%-------------------------------------------------------------------
-module(program_api).

-behaviour(gen_server).

-export([start_link/0, port/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(SERVER, ?MODULE).
-define(TABLE, ?MODULE).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?SERVER}, ?MODULE, [], []).

%% The port the API bound (api_port 0 picks a free one).
-spec port() -> inet:port_number().
port() ->
    case ets:info(?TABLE) of
        undefined -> 0;
        _ -> ets:lookup_element(?TABLE, port, 2)
    end.

init([]) ->
    Port = program_env:get(api_port, 0),
    case gen_tcp:listen(Port, [binary, {packet, raw}, {active, false}, {ip, {127, 0, 0, 1}},
                                  {reuseaddr, true}, {backlog, 16}]) of
        {ok, L} ->
            {ok, Bound} = inet:port(L),
            ets:new(?TABLE, [named_table, public, set, {read_concurrency, true}]),
            ets:insert(?TABLE, {port, Bound}),
            Self = self(),
            Pid = spawn_link(fun() -> accept(L, Self) end),
            {ok, #{listen => L, acceptor => Pid}};
        {error, Reason} ->
            {stop, {api_listen_failed, Reason}}
    end.

handle_call(_Request, _From, S) -> {reply, ok, S}.
handle_cast(_Msg, S) -> {noreply, S}.

handle_info({'EXIT', Pid, _}, #{acceptor := Pid} = S) ->
    {stop, acceptor_exited, S};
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

serve(S) ->
    _ = inet:setopts(S, [{packet, http_bin}, {active, false}]),
    case gen_tcp:recv(S, 0, 5000) of
        {ok, {http_request, Method, {abs_path, Path}, _}} ->
            drain(S),
            respond(S, Method, Path);
        _ -> ok
    end,
    gen_tcp:close(S).

drain(S) ->
    case gen_tcp:recv(S, 0, 2000) of
        {ok, {http_header, _, _, _, _}} -> drain(S);
        {ok, http_eoh} -> ok;
        _ -> ok
    end.

respond(S, 'GET', <<"/now">>) ->
    Body = case program_queue:now() of
               idle -> <<"{}">>;
               Now -> json:encode(#{title => unicode:characters_to_binary(maps:get(title, Now)),
                                   ref => unicode:characters_to_binary(maps:get(ref, Now)),
                                   since_ms => maps:get(since_ms, Now, 0),
                                   queue_len => length(program_queue:upcoming())})
           end,
    reply(S, <<"200 OK">>, Body);
respond(S, 'GET', <<"/queue">>) ->
    reply(S, <<"200 OK">>, json:encode([unicode:characters_to_binary(maps:get(title, T))
                                        || T <- program_queue:upcoming()]));
respond(S, 'POST', <<"/skip">>) ->
    ok = program_queue:skip(),
    reply(S, <<"200 OK">>, <<"{}">>);
respond(S, _, _) ->
    reply(S, <<"404 Not Found">>, <<"{}">>).

reply(S, Status, Body0) ->
    %% json:encode returns iodata; the length needs a binary.
    Body = iolist_to_binary(Body0),
    gen_tcp:send(S, ["HTTP/1.1 ", Status, "\r\nContent-Type: application/json\r\nContent-Length: ",
                     integer_to_list(byte_size(Body)), "\r\nConnection: close\r\n\r\n", Body]).
