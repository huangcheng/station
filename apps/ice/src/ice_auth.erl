%%%-------------------------------------------------------------------
%% @doc Listener and source authentication, aligned to Icecast 2.4.4
%% auth.c, auth_htpasswd.c and auth_url.c. A mount's <authentication
%% type="htpasswd|url"> selects the mechanism; listeners are checked before
%% any response is sent, sources before the mount is attached.
%% @end
%%%-------------------------------------------------------------------
-module(ice_auth).

-behaviour(gen_server).

-export([start_link/0, code_change/3]).
-export([mount/1, add_user/3, delete_user/2, list_users/1]).
-export([listener/5, listener_remove/6, source/4, mount_event/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-define(SERVER, ?MODULE).
-define(HTTP_TIMEOUT, 5000).
-define(DEFAULT_AUTH_HEADER, <<"icecast-auth-user: 1">>).
-define(DEFAULT_TIMELIMIT_HEADER, <<"icecast-auth-timelimit:">>).

%% The auth server exists mainly as a stable owner for httpc profile state
%% and to serialise htpasswd file writes.
-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?SERVER}, ?MODULE, [], []).

%% ------------------------------------------------------------------
%% Config access
%% ------------------------------------------------------------------

%% The authenticator configured for Mount:
%%   {ok, #{type := htpasswd | url, options := #{atom() => string()}}} | {error, no_auth}
-spec mount(binary()) -> {ok, map()} | {error, no_auth}.
mount(Mount) ->
    case ice_config:mount(Mount) of
        {ok, #{authentication := #{type := Type} = A}} when Type =/= "" ->
            {ok, A#{type => list_to_atom(Type)}};
        _ ->
            {error, no_auth}
    end.

option(Auth, Name, Default) ->
    maps:get(Name, maps:get(options, Auth, #{}), Default).

%% ------------------------------------------------------------------
%% Listener authentication
%% ------------------------------------------------------------------

%% Decide for a listener before any bytes are sent.
%%   {ok, #{timelimit => Seconds | undefined}} | {error, rejected}
-spec listener(binary(), [{binary(), binary()}], pos_integer(), binary(), binary()) ->
    {ok, map()} | {error, rejected}.
listener(Mount, Headers, ClientId, Ip, Agent) ->
    case mount(Mount) of
        {error, no_auth} ->
            {ok, #{timelimit => undefined}};
        {ok, Auth} ->
            {User, Pass} = case ice_http:basic_auth(Headers) of
                undefined -> {<<>>, <<>>};
                UP -> UP
            end,
            Result = case Auth of
                #{type := htpasswd} -> htpasswd_check(Auth, Mount, User, Pass);
                #{type := url} -> url_listener_add(Auth, Mount, Headers, ClientId, Ip, Agent, User, Pass)
            end,
            case Result of
                ok -> {ok, #{timelimit => undefined}};
                {ok, Timelimit} -> {ok, #{timelimit => Timelimit}};
                {error, Message} ->
                    ice_log:info("auth: listener ~s on ~ts rejected: ~p", [Ip, Mount, Message]),
                    {error, rejected}
            end
    end.

-spec listener_remove(binary(), [{binary(), binary()}], pos_integer(), binary(), binary(), non_neg_integer()) -> ok.
listener_remove(Mount, Headers, ClientId, Ip, Agent, DurationSec) ->
    case mount(Mount) of
        {ok, #{type := url} = Auth} ->
            Url = option(Auth, listener_remove, ""),
            case Url of
                "" -> ok;
                _ ->
                    {User, Pass} = creds(Headers),
                    gen_server:cast(?SERVER, {post, Url, [
                        {<<"action">>, <<"listener_remove">>},
                        {<<"mount">>, Mount}, {<<"server">>, server()}, {<<"port">>, port_str()},
                        {<<"user">>, User}, {<<"pass">>, Pass},
                        {<<"client">>, integer_to_binary(ClientId)}, {<<"duration">>, integer_to_binary(DurationSec)},
                        {<<"ip">>, Ip}, {<<"agent">>, Agent}]})
            end;
        {ok, #{type := htpasswd}} ->
            {User, _} = creds(Headers),
            gen_server:cast(?SERVER, {logout, Mount, User});
        _ ->
            ok
    end.

%% ------------------------------------------------------------------
%% Source authentication (stream_auth)
%% ------------------------------------------------------------------

-spec source(binary(), binary(), binary(), binary()) -> ok | {error, rejected}.
source(Mount, User, Pass, Ip) ->
    case mount(Mount) of
        {ok, #{type := url} = Auth} ->
            case option(Auth, stream_auth, "") of
                "" -> ok;
                Url ->
                    case gen_server:call(?SERVER, {post_sync_headers, Url, [
                            {<<"action">>, <<"stream_auth">>}, {<<"mount">>, Mount},
                            {<<"server">>, server()}, {<<"port">>, port_str()},
                            {<<"user">>, User}, {<<"pass">>, Pass}, {<<"ip">>, Ip}], Auth}) of
                        {ok, _} -> ok;
                        {error, Msg} -> {error, Msg}
                    end
            end;
        _ ->
            ok
    end.

%% ------------------------------------------------------------------
%% Mount lifecycle notifications (mount_add / mount_remove)
%% ------------------------------------------------------------------

-spec mount_event(add | remove, binary()) -> ok.
mount_event(Event, Mount) ->
    case mount(Mount) of
        {ok, #{type := url} = Auth} ->
            Url = option(Auth, mount_event_option(Event), ""),
            case Url of
                "" -> ok;
                _ ->
                    gen_server:cast(?SERVER, {post, Url, [
                        {<<"action">>, mount_event_name(Event)}, {<<"mount">>, Mount},
                        {<<"server">>, server()}, {<<"port">>, port_str()}]})
            end;
        _ ->
            ok
    end.

%% Config option name (atom) and POST action (binary) for a mount event.
mount_event_option(add) -> mount_add;
mount_event_option(remove) -> mount_remove.

mount_event_name(add) -> <<"mount_add">>;
mount_event_name(remove) -> <<"mount_remove">>.

%% ------------------------------------------------------------------
%% htpasswd
%% ------------------------------------------------------------------

%% Users are "name:md5hex" lines, the format Icecast's htpasswd writes.
htpasswd_check(Auth, Mount, User, Pass) ->
    File = option(Auth, filename, ""),
    case User =:= <<>> orelse Pass =:= <<>> of
        true -> {error, <<"no credentials">>};
        false ->
            Expected = binary_to_hex(crypto:hash(md5, Pass)),
            Found = [L || L <- read_users(File), binary:split(L, <<":">>) =:= [User, Expected]],
            case Found of
                [] -> {error, <<"unknown user">>};
                _ ->
                    Duplicates = option(Auth, allow_duplicate_users, "1"),
                    Logged = gen_server:call(?SERVER, {logged_in, Mount, User}),
                    case Logged > 0 andalso Duplicates =:= "0" of
                        true -> {error, <<"duplicate login">>};
                        false -> gen_server:call(?SERVER, {login, Mount, User}), ok
                    end
            end
    end.

read_users(File) ->
    case file:read_file(File) of
        {ok, B} -> [L || L <- binary:split(B, <<"\n">>, [global, trim_all]), L =/= <<>>];
        _ -> []
    end.

write_users(File, Lines) ->
    ok = filelib:ensure_dir(File),
    file:write_file(File, [[L, <<"\n">>] || L <- Lines]).

user_of(Line) ->
    case binary:split(Line, <<":">>) of
        [U, _] -> U;
        _ -> <<>>
    end.

add_user(#{type := htpasswd, options := #{filename := File}}, User, Pass) ->
    gen_server:call(?SERVER, {add_user, File, User, Pass});
add_user(_, _, _) ->
    {error, unsupported}.

delete_user(#{type := htpasswd, options := #{filename := File}}, User) ->
    gen_server:call(?SERVER, {delete_user, File, User});
delete_user(_, _) ->
    {error, unsupported}.

list_users(#{type := htpasswd, options := #{filename := File}}) ->
    [user_of(L) || L <- read_users(File)];
list_users(_) ->
    [].

binary_to_hex(B) ->
    << <<(hex_digit(N div 16)), (hex_digit(N rem 16))>> || <<N:8>> <= B >>.

hex_digit(N) when N < 10 -> $0 + N;
hex_digit(N) -> $a + N - 10.

%% ------------------------------------------------------------------
%% URL auth
%% ------------------------------------------------------------------

url_listener_add(Auth, Mount, Headers, ClientId, Ip, Agent, User, Pass) ->
    Url = option(Auth, listener_add, ""),
    case Url of
        "" -> ok;
        _ ->
            Base = [{<<"action">>, <<"listener_add">>}, {<<"mount">>, Mount},
                    {<<"server">>, server()}, {<<"port">>, port_str()},
                    {<<"user">>, User}, {<<"pass">>, Pass},
                    {<<"client">>, integer_to_binary(ClientId)}, {<<"ip">>, Ip}, {<<"agent">>, Agent}],
            %% mount includes the query string for listener_add, per the docs.
            Forwarded = forward_headers(Auth, Headers),
            case gen_server:call(?SERVER, {post_sync_headers, Url, Base ++ Forwarded, Auth}) of
                {ok, Timelimit} -> {ok, Timelimit};
                {error, Msg} -> {error, Msg}
            end
    end.

%% Named client headers are forwarded, prefixed, as POST parameters.
forward_headers(Auth, Headers) ->
    case option(Auth, headers, "") of
        "" -> [];
        Names ->
            Prefix = unicode:characters_to_binary(option(Auth, header_prefix, "")),
            Wanted = [string:lowercase(string:trim(unicode:characters_to_binary(N)))
                      || N <- string:split(Names, ",", all)],
            [{<<Prefix/binary, (string:lowercase(N))/binary>>, V}
             || {N, V} <- Headers, lists:member(string:lowercase(N), Wanted)]
    end.

creds(Headers) ->
    case ice_http:basic_auth(Headers) of
        undefined -> {<<>>, <<>>};
        UP -> UP
    end.

server() ->
    unicode:characters_to_binary(ice_config:get(hostname)).

port_str() ->
    integer_to_binary(ice_listener:port()).

%% ------------------------------------------------------------------
%% Server: htpasswd logins, file writes, and HTTP posts via httpc
%% ------------------------------------------------------------------

init([]) ->
    application:ensure_all_started(inets),
    {ok, #{logins => #{}}}.

handle_call({logged_in, Mount, User}, _From, State) ->
    {reply, maps:get({Mount, User}, maps:get(logins, State, #{}), 0), State};
handle_call({add_user, File, User, Pass}, _From, State) ->
    Hash = binary_to_hex(crypto:hash(md5, Pass)),
    Keep = [L || L <- read_users(File), user_of(L) =/= User],
    ok = write_users(File, Keep ++ [<<User/binary, ":", Hash/binary>>]),
    {reply, ok, State};
handle_call({delete_user, File, User}, _From, State) ->
    Keep = [L || L <- read_users(File), user_of(L) =/= User],
    ok = write_users(File, Keep),
    {reply, ok, State};
%% Recorded synchronously so a second login checked right after the first
%% is seen as a duplicate.
handle_call({login, Mount, User}, _From, State) ->
    Key = {Mount, User},
    Logins = maps:update_with(Key, fun(N) -> N + 1 end, 1, State),
    {reply, ok, maps:put(logins, Logins, State)};
handle_call({post_sync, Url, Fields}, _From, State) ->
    {reply, post(Url, Fields, fun(_) -> ok end), State};
handle_call({post_sync_headers, Url, Fields, Auth}, _From, State) ->
    {reply, post(Url, Fields, fun(RespHeaders) -> judge(RespHeaders, Auth) end), State};
handle_call(_Request, _From, State) ->
    {reply, ok, State}.

handle_cast({logout, Mount, User}, State) ->
    Key = {Mount, User},
    Logins = case maps:get(Key, maps:get(logins, State, #{}), 0) of
        N when N > 1 -> maps:put(Key, N - 1, maps:get(logins, State, #{}));
        _ -> maps:remove(Key, maps:get(logins, State, #{}))
    end,
    {noreply, State#{logins => Logins}};
handle_cast({post, Url, Fields}, State) ->
    _ = post(Url, Fields, fun(_) -> ok end),
    {noreply, State};
handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

%% POST application/x-www-form-urlencoded. Fun receives the response
%% headers on 2xx; a connection failure or non-2xx returns {error, _}.
post(Url, Fields, Fun) ->
    Body = uri_string:compose_query([{K, V} || {K, V} <- Fields]),
    Request = {Url, [], "application/x-www-form-urlencoded", Body},
    case httpc:request(post, Request, [{timeout, ?HTTP_TIMEOUT}], [{body_format, binary}]) of
        {ok, {{_, Status, _}, RespHeaders, _}} when Status div 100 =:= 2 -> Fun(RespHeaders);
        {ok, {{_, Status, _}, _, _}} -> {error, {http_status, Status}};
        {error, Reason} -> {error, Reason}
    end.

%% The listener is accepted when the response carries auth_header. A
%% timelimit_header, when present, sets how long the listener may stay.
judge(RespHeaders, Auth) ->
    AuthHeader = header_value(Auth, auth_header, ?DEFAULT_AUTH_HEADER),
    TimelimitHeader = header_value(Auth, timelimit_header, ?DEFAULT_TIMELIMIT_HEADER),
    case header_match(RespHeaders, AuthHeader) of
        false ->
            {error, <<"auth header missing">>};
        true ->
            case header_starts(RespHeaders, string:trim(binary:replace(TimelimitHeader, <<":">>, <<>>))) of
                undefined -> {ok, undefined};
                Secs ->
                    case string:to_integer(string:trim(Secs)) of
                        {N, _} when N >= 0 -> {ok, N};
                        _ -> {error, <<"invalid timelimit header">>}
                    end
            end
    end.

header_value(Auth, Name, Default) ->
    case option(Auth, Name, "") of
        "" -> Default;
        V -> unicode:characters_to_binary(V)
    end.

%% "Name: value" as given in the config, matched case-insensitively.
header_match(RespHeaders, Expected) ->
    [Name, Value] = binary:split(string:trim(Expected), <<":">>),
    case header_starts(RespHeaders, <<(string:trim(Name))/binary>>) of
        undefined -> false;
        V -> string:lowercase(V) =:= string:lowercase(string:trim(Value))
    end.

%% Value of the first response header whose name starts with Prefix.
%% httpc returns header names and values as strings.
header_starts(RespHeaders, Prefix) ->
    LP = string:lowercase(unicode:characters_to_list(Prefix)),
    L = length(LP),
    Match = [string:trim(V) || {N, V} <- RespHeaders,
             length(N) >= L, string:lowercase(N) =:= LP orelse
                 lists:prefix(LP, string:lowercase(N))],
    case Match of
        [V | _] -> unicode:characters_to_binary(V);
        [] -> undefined
    end.

%%% Identity: no record state changed in this release.
-spec code_change(term(), term(), term()) -> {ok, term()}.
code_change(_OldVsn, State, _Extra) -> {ok, State}.
