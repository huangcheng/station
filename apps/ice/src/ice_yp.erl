%%%-------------------------------------------------------------------
%% @doc YP directory listing, aligned to Icecast 2.4.4 yp.c. A public
%% mount is announced to each <directory> with
%%   action=add&sn=&genre=&cpswd=&desc=&url=&listenurl=&type=&stype=&b=&<audio_info>
%% the directory answers with a "Sid: N" header, then every
%% yp-touch-interval (first after 5 s)
%%   action=touch&sid=&st=&listeners=&max_listeners=&stype=
%% and on detach
%%   action=remove&sid=
%% A failed add is logged and not retried until the mount reconnects.
%% @end
%%%-------------------------------------------------------------------
-module(ice_yp).

-behaviour(gen_server).

-export([start_link/0, mount_up/1, mount_down/1, title_changed/1, sid/2, code_change/3]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-define(SERVER, ?MODULE).
-define(FIRST_TOUCH_SEC, 5).
-define(HTTP_TIMEOUT, 5000).

%% One entry per (mount, directory url): #{Sid, Url, Mount, TouchSec, Timer}
-record(st, {
    entries = #{} :: #{binary() => #{sid => binary(), url => string(), mount => binary(),
                                      touch => pos_integer(), timer => reference() | undefined}}
}).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?SERVER}, ?MODULE, [], []).

%% A source attached to Mount: list it on every directory if it is public.
-spec mount_up(binary()) -> ok.
mount_up(Mount) ->
    gen_server:cast(?SERVER, {mount_up, Mount}).

-spec mount_down(binary()) -> ok.
mount_down(Mount) ->
    gen_server:cast(?SERVER, {mount_down, Mount}).

-spec title_changed(binary()) -> ok.
title_changed(Mount) ->
    gen_server:cast(?SERVER, {title_changed, Mount}).

%% The sid a directory assigned to Mount (tests, diagnostics).
-spec sid(string(), binary()) -> binary() | undefined.
sid(Url, Mount) ->
    gen_server:call(?SERVER, {sid, Url, Mount}).

%% ------------------------------------------------------------------

init([]) ->
    application:ensure_all_started(inets),
    {ok, #st{}}.

handle_call({sid, Url, Mount}, _From, S) ->
    case maps:get({Url, Mount}, S#st.entries, undefined) of
        #{sid := Sid} -> {reply, Sid, S};
        _ -> {reply, undefined, S}
    end;
handle_call(_Request, _From, S) ->
    {reply, ok, S}.

handle_cast({mount_up, Mount}, S) ->
    {noreply, lists:foldl(fun(Url, Acc) -> add(Url, Mount, Acc) end, S, directories())};
handle_cast({mount_down, Mount}, S) ->
    {noreply, remove_all(Mount, S)};
handle_cast({title_changed, Mount}, S) ->
    %% A title change triggers a touch on every directory for the mount.
    {noreply, maps:fold(fun({_Url, M}, E, Acc) when M =:= Mount ->
                                do_touch(E), Acc;
                           (_, _, Acc) -> Acc
                        end, S, S#st.entries)};
handle_cast(_Msg, S) ->
    {noreply, S}.

handle_info({touch, Url, Mount}, S) ->
    case maps:get({Url, Mount}, S#st.entries, undefined) of
        #{sid := Sid} = E when Sid =/= <<>> ->
            do_touch(E),
            {noreply, schedule(Url, Mount, E, S)};
        _ ->
            {noreply, S}
    end;
handle_info(_Info, S) ->
    {noreply, S}.

terminate(_Reason, _S) ->
    ok.

%% ------------------------------------------------------------------

directories() ->
    [maps:get(yp_url, D) || D <- ice_config:get(directories), maps:get(yp_url, D, "") =/= ""].

%% The docs: public defaults to -1 (the source decides); the mount's
%% <public> forces 0 or 1.
public(Mount) ->
    Source = ice_stats:get({source, Mount}, <<"ice-public">>),
    case ice_hooks:mount_settings(Mount, ice_config:mount(Mount)) of
        %% Icecast's <no-yp> (cfgfile.c:730): a value of 0 sets the
        %% sentinel that means never list, whatever <public> or the
        %% source says; any other value clears it.
        {ok, #{no_yp := "0"}} -> false;
        {ok, #{public := "0"}} -> false;
        {ok, #{public := "1"}} -> true;
        _ ->
            case Source of
                <<"1">> -> true;
                <<"1", _/binary>> -> true;
                _ -> false
            end
    end.

touch_interval(Url) ->
    [D | _] = [D || D <- ice_config:get(directories), maps:get(yp_url, D, "") =:= Url] ++
               [#{}],
    max(1, maps:get(yp_touch_interval, D, 300)).

%% Add (or skip when private). The first touch follows 5 s after a good add.
add(Url, Mount, S) ->
    case public(Mount) of
        false ->
            S;
        true ->
            Fields = add_fields(Url, Mount),
            case post(Url, Fields) of
                {ok, Sid} when Sid =/= <<>> ->
                    E = #{sid => Sid, url => Url, mount => Mount, touch => touch_interval(Url), timer => undefined},
                    schedule(Url, Mount, E, S#st{entries = maps:put({Url, Mount}, E, S#st.entries)});
                {ok, _} ->
                    ice_log:warning("yp: ~ts: directory gave no sid for ~ts", [Url, Mount]),
                    S;
                {error, Reason} ->
                    ice_log:warning("yp: ~ts: add ~ts failed: ~p", [Url, Mount, Reason]),
                    S
            end
    end.

add_fields(_Url, Mount) ->
    Server = unicode:characters_to_binary(ice_config:get(hostname)),
    Port = integer_to_binary(ice_listener:port()),
    G = fun(K, D) -> case ice_stats:get({source, Mount}, K) of undefined -> D; V -> V end end,
    AudioInfo = audio_info(Mount),
    [{<<"action">>, <<"add">>},
     {<<"sn">>, G(<<"ice-name">>, Mount)},
     {<<"genre">>, G(<<"ice-genre">>, <<>>)},
     {<<"cpswd">>, <<>>},
     {<<"desc">>, G(<<"ice-description">>, <<>>)},
     {<<"url">>, G(<<"ice-url">>, <<>>)},
     {<<"listenurl">>, ice_stats:listenurl(Mount)},
     {<<"type">>, G(<<"content-type">>, <<"audio/mpeg">>)},
     {<<"stype">>, G(<<"ice-subtype">>, G(<<"subtype">>, <<>>))},
     {<<"b">>, G(<<"ice-bitrate">>, <<>>)},
     {<<"public">>, <<"1">>},
     {<<"server">>, Server},
     {<<"port">>, Port},
     {<<"mount">>, Mount}] ++ AudioInfo.

%% audio_info is "samplerate=44100;quality=10%2e0;channels=2": each k=v
%% becomes its own POST field, as yp.c's add_yp_info does.
audio_info(Mount) ->
    case ice_stats:get({source, Mount}, <<"audio-info">>) of
        undefined -> [];
        Info ->
            [{unicode:characters_to_binary(K), unicode:characters_to_binary(V)}
             || P <- binary:split(Info, <<";">>, [global]), P =/= <<>>,
                [K, V] <- [binary:split(P, <<"=">>)]]
    end.

do_touch(#{sid := Sid, url := Url, mount := Mount}) ->
    Listeners = integer_to_binary(ice_stats:get({listeners, Mount})),
    Max = case ice_hooks:mount_settings(Mount, ice_config:mount(Mount)) of
        {ok, #{max_listeners := N}} -> N;
        _ -> <<"unlimited">>
    end,
    Fields = [{<<"action">>, <<"touch">>}, {<<"sid">>, Sid},
              {<<"st">>, song_title(Mount)}, {<<"listeners">>, Listeners},
              {<<"max_listeners">>, Max},
              {<<"stype">>, case ice_stats:get({source, Mount}, <<"ice-subtype">>) of
                                 undefined -> <<>>; V -> V end}],
    case post(Url, Fields) of
        {ok, _} -> ok;
        {error, Reason} ->
            ice_log:warning("yp: ~ts: touch ~ts failed: ~p", [Url, Mount, Reason])
    end.

song_title(Mount) ->
    case ice_stats:get({source, Mount}, <<"title">>) of undefined -> <<>>; V -> V end.

schedule(Url, Mount, E, S) ->
    case E of
        #{timer := T} when is_reference(T) -> erlang:cancel_timer(T);
        _ -> ok
    end,
    After = case maps:get(timer, E, undefined) of
        undefined -> ?FIRST_TOUCH_SEC * 1000;        %% first touch 5 s after add
        _ -> maps:get(touch, E) * 1000
    end,
    T1 = erlang:send_after(After, self(), {touch, Url, Mount}),
    E1 = E#{timer => T1},
    S#st{entries = maps:put({Url, Mount}, E1, S#st.entries)}.

remove_all(Mount, S) ->
    ToRemove = [{K, E} || {K = {_Url, M}, E} <- maps:to_list(S#st.entries), M =:= Mount],
    lists:foreach(fun({_, E}) -> do_remove(E) end, ToRemove),
    S#st{entries = maps:without([K || {K, _} <- ToRemove], S#st.entries)}.

do_remove(#{sid := Sid, url := Url, timer := T}) ->
    _ = case T of undefined -> ok; _ -> erlang:cancel_timer(T) end,
    _ = post(Url, [{<<"action">>, <<"remove">>}, {<<"sid">>, Sid}]),
    ok.

%% ------------------------------------------------------------------
%% HTTP: POST application/x-www-form-urlencoded; a 2xx returns the
%% response headers. The Sid for an add is read from the "Sid:" header.
%% ------------------------------------------------------------------

post(Url, Fields) ->
    Body = uri_string:compose_query([{K, V} || {K, V} <- Fields, V =/= undefined]),
    Req = {Url, [], "application/x-www-form-urlencoded", Body},
    Timeout = case [D || D <- ice_config:get(directories), maps:get(yp_url, D, "") =:= Url] of
        [D | _] -> timer:seconds(max(1, maps:get(yp_url_timeout, D, 15)));
        [] -> ?HTTP_TIMEOUT
    end,
    case httpc:request(post, Req, [{timeout, Timeout}], [{body_format, binary}]) of
        {ok, {{_, Status, _}, Headers, _}} when Status div 100 =:= 2 ->
            {ok, sid_from(Headers)};
        {ok, {{_, Status, _}, _, _}} ->
            {error, {http_status, Status}};
        {error, Reason} ->
            {error, Reason}
    end.

sid_from(Headers) ->
    case [string:trim(V) || {N, V} <- Headers, string:lowercase(N) =:= "sid"] of
        [Sid | _] -> unicode:characters_to_binary(Sid);
        [] -> <<>>
    end.

%%% Identity: no record state changed in this release.
-spec code_change(term(), term(), term()) -> {ok, term()}.
code_change(_OldVsn, State, _Extra) -> {ok, State}.
