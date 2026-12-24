%%%-------------------------------------------------------------------
%% @doc The SOURCE client. Owns the connection to the server: the
%% handshake with playout's ice-* headers, every MP3 frame the encoder
%% produces, and the reconnect with backoff whenever the socket closes.
%% The encoder keeps running across reconnects, so the audio does not
%% restart at the top of a track when the server does.
%% @end
%%%-------------------------------------------------------------------
-module(playout_source).

-behaviour(gen_server).

-export([start_link/0, start_link/2, title/1, title/2, connected/0, connected/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(SERVER, ?MODULE).
-define(BACKOFF_MAX_MS, 30000).

-record(state, {
    socket :: gen_tcp:socket() | undefined,
    title = <<>> :: binary(),
    backoff = 1000 :: pos_integer(),
    url :: string(),
    port :: inet:port_number(),
    mount :: string(),
    %% An instance's supervisor, through which it finds the instance's
    %% encoder and queue; the single client uses the registered ones.
    sup :: pid() | undefined,
    name = "playout" :: string()
}).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?SERVER}, ?MODULE, [], []).

%% An instance's client for one playlist: the mount is "/" ++ Name, the
%% ice-name is Name, and it finds this instance's encoder and queue
%% through the instance's supervisor.
-spec start_link(string(), pid()) -> {ok, pid()} | {error, term()}.
start_link(Name, Sup) ->
    gen_server:start_link(?MODULE, {instance, Name, Sup}, []).

%% The title for the current track, sent to the server's /admin/metadata
%% so listeners see it without a reconnect, and kept for the next
%% handshake's ice-title.
-spec title(string()) -> ok.
title(Title) ->
    gen_server:cast(?SERVER, {title, unicode:characters_to_binary(Title)}).

-spec title(pid(), string()) -> ok.
title(Source, Title) ->
    gen_server:cast(Source, {title, unicode:characters_to_binary(Title)}).

%% Is the server connected right now. false when this process is not
%% running yet, so the queue may ask during startup without crashing.
-spec connected() -> boolean().
connected() ->
    case whereis(?SERVER) of
        undefined -> false;
        _ -> connected(?SERVER)
    end.

-spec connected(pid()) -> boolean().
%% false when the client is not running, so the queue may ask during
%% startup or shutdown without crashing.
connected(Source) ->
    try gen_server:call(Source, connected, 1000)
    catch exit:_ -> false end.

init([]) ->
    process_flag(trap_exit, true),
    #{"host" := Host, "port" := Port} = parse_url(playout_env:get(url, "http://127.0.0.1:8000")),
    self() ! connect,
    {ok, #state{url = Host, port = Port, mount = playout_env:get(mount, "/playout"),
                name = playout_env:get(name, "playout")}};
init({instance, Name, Sup}) ->
    process_flag(trap_exit, true),
    #{"host" := Host, "port" := Port} = parse_url(playout_env:get(url, "http://127.0.0.1:8000")),
    self() ! connect,
    {ok, #state{url = Host, port = Port, mount = "/" ++ Name, sup = Sup, name = Name}}.

handle_call(connected, _From, #state{socket = Socket} = S) -> {reply, is_port(Socket), S};
handle_call(_Request, _From, S) -> {reply, ok, S}.

handle_cast({title, Title}, S) ->
    ok = send_metadata(Title, S),
    {noreply, S#state{title = Title}};
handle_cast(_Msg, S) -> {noreply, S}.

handle_info(connect, #state{socket = undefined} = S) ->
    case connect(S) of
        {ok, Socket} ->
            {noreply, S#state{socket = Socket, backoff = 1000}};
        {error, Reason} ->
            logger:warning("playout: cannot connect to ~s:~p: ~p; retrying in ~p ms",
                           [S#state.url, S#state.port, Reason, S#state.backoff]),
            erlang:send_after(S#state.backoff, self(), connect),
            {noreply, S#state{backoff = next_backoff(S#state.backoff)}}
    end;
handle_info(connect, S) ->
    {noreply, S};
handle_info({mp3, Bytes}, #state{socket = Socket} = S) when is_port(Socket) ->
    case gen_tcp:send(Socket, Bytes) of
        ok -> {noreply, S};
        {error, _} -> {noreply, lost(S)}
    end;
handle_info({mp3, _}, S) ->
    {noreply, S};
handle_info({tcp, Socket, _}, #state{socket = Socket} = S) ->
    {noreply, S};
handle_info({tcp_closed, Socket}, #state{socket = Socket} = S) ->
    {noreply, lost(S)};
handle_info({tcp_error, Socket, _}, #state{socket = Socket} = S) ->
    {noreply, lost(S)};
handle_info(_Info, S) ->
    {noreply, S}.

terminate(_Reason, #state{socket = Socket}) ->
    case is_port(Socket) of true -> gen_tcp:close(Socket); false -> ok end,
    ok.

code_change(_OldVsn, S, _Extra) -> {ok, S}.

%% ------------------------------------------------------------------

%% The server went away: close, back off, reconnect. The encoder is not
%% touched, so what it produces meanwhile is simply not delivered.
lost(#state{socket = Socket, backoff = B} = S) ->
    case is_port(Socket) of true -> gen_tcp:close(Socket); false -> ok end,
    logger:info("playout: connection to ~s:~p lost; reconnecting in ~p ms", [S#state.url, S#state.port, B]),
    erlang:send_after(B, self(), connect),
    S#state{socket = undefined, backoff = next_backoff(B)}.

next_backoff(B) when B * 2 > ?BACKOFF_MAX_MS -> ?BACKOFF_MAX_MS;
next_backoff(B) -> B * 2.

connect(#state{url = Host, port = Port, mount = Mount, title = Title} = S) ->
    case gen_tcp:connect(Host, Port, [binary, {packet, raw}, {active, true}, {nodelay, true}], 3000) of
        {ok, Socket} ->
            Handshake = handshake(Mount, Title, S),
            case gen_tcp:send(Socket, Handshake) of
                ok ->
                    case read_response(Socket) of
                        ok ->
                            logger:info("playout: connected to ~s:~p as source for ~s", [Host, Port, Mount]),
                            ok = subscribe_encoder(S),
                            %% A (re)connected mount has no title stat yet: the
                            %% handshake's ice-title is a source stat of its own.
                            %% Send the current title through /admin/metadata.
                            case Title of
                                <<>> -> ok;
                                _ -> ok = send_metadata(Title, S)
                            end,
                            %% Now someone can hear: let the queue play.
                            source_connected(S),
                            {ok, Socket};
                        {error, Reason} ->
                            gen_tcp:close(Socket),
                            {error, Reason}
                    end;
                {error, Reason} ->
                    gen_tcp:close(Socket),
                    {error, Reason}
            end;
        {error, Reason} ->
            {error, Reason}
    end.

%% The instance's encoder and queue, found through its supervisor; the
%% registered ones by name. The queue is looked up when the connection
%% is up, by which time it has started.
subscribe_encoder(#state{sup = undefined}) -> playout_encoder:subscribe(self());
subscribe_encoder(#state{sup = Sup}) ->
    case playout_instance:sibling(Sup, playout_encoder) of
        undefined -> ok;
        E -> playout_encoder:subscribe(E, self())
    end.

source_connected(#state{sup = undefined}) -> playout_queue:source_connected();
source_connected(#state{sup = Sup}) ->
    case playout_instance:sibling(Sup, playout_queue) of
        undefined -> ok;
        Q -> gen_server:cast(Q, play)
    end.

%% SOURCE /mount ICE/1.0 with the headers the station reads at attach.
handshake(Mount, Title, #state{name = Name}) ->
    Password = playout_env:get(password, ""),
    Bitrate = integer_to_list(playout_env:get(bitrate, 192)),
    TitleHeader = case Title of <<>> -> []; _ -> ["ice-title: ", Title, "\r\n"] end,
    ["SOURCE ", Mount, " ICE/1.0\r\n",
     "Authorization: Basic ", base64:encode("source:" ++ Password), "\r\n",
     "Content-Type: audio/mpeg\r\n",
     "ice-name: ", Name, "\r\n",
     "ice-genre: playout\r\n",
     "ice-url: ", "http://radio.example.com", "\r\n",
     "ice-description: ", "playout: a music directory, broadcast\r\n",
     "ice-public: 0\r\n",
     "bitrate: ", Bitrate, "\r\n",
     TitleHeader,
     "\r\n"].

%% The server answers HTTP/1.0 200 OK before the stream; anything else
%% is a refusal and the reason.
read_response(Socket) ->
    receive
        {tcp, Socket, <<"HTTP/1.0 200 OK", _/binary>>} -> ok;
        {tcp, Socket, <<"HTTP/1.1 200", _/binary>>} -> ok;
        {tcp, Socket, Line} -> {error, {refused, binary:part(Line, 0, min(byte_size(Line), 40))}};
        {tcp_closed, Socket} -> {error, closed}
    after 3000 -> {error, timeout}
    end.

%% /admin/metadata with the admin credentials: the core accepts admin or
%% the mount's own credentials for mount-specific commands, and playout
%% has no <mount> block of its own unless the operator writes one.
send_metadata(Title, #state{url = Host, port = Port, mount = Mount}) ->
    Admin = playout_env:get(admin_password, ""),
    Song = uri_string:quote(Title),
    Req = ["GET /admin/metadata?mount=", Mount, "&mode=updinfo&song=", Song, " HTTP/1.1\r\n",
           "Host: ", Host, "\r\n",
           "Authorization: Basic ", base64:encode("admin:" ++ Admin), "\r\n",
           "Connection: close\r\n\r\n"],
    spawn(fun() ->
              case gen_tcp:connect(Host, Port, [binary, {packet, raw}, {active, false}], 3000) of
                  {ok, S} -> gen_tcp:send(S, Req), _ = gen_tcp:recv(S, 0, 3000), gen_tcp:close(S);
                  _ -> ok
              end
          end),
    ok.

parse_url("http://" ++ Rest) ->
    [HostPort | _] = string:split(Rest, "/"),
    case string:split(HostPort, ":") of
        [H, P] -> #{"host" => H, "port" => list_to_integer(P)};
        [H] -> #{"host" => H, "port" => 80}
    end.
