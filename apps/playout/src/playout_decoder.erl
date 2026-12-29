%%%-------------------------------------------------------------------
%% @doc One short-lived process per track: opens ffmpeg on the file (or
%% the extracted zip member), reads PCM at real-time pace and hands it to
%% the encoder. Exits normally at the end of the track; on skip it exits
%% at once. A file ffmpeg cannot decode exits {decoder_failed, Reason}.
%% @end
%%%-------------------------------------------------------------------
-module(playout_decoder).

-export([start_link/1, start_link/2, start_link/3, current/0, current/1, report/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).


-type track() :: #{ref := string(), title := string(), kind := file | zip_member}.

%% Start playing Track now. The caller is told {track_done, self()} when
%% the track ends or is skipped.
-spec start_link(track()) -> {ok, pid()} | {error, term()}.
start_link(Track) ->
    start_link(Track, playout_encoder).

%% Encoder is the encoder this decoder feeds: the registered one for the
%% single instance, an instance's own pid otherwise. Name scopes the
%% "current decoder" registration so instances do not take each other's.
-spec start_link(track(), pid() | atom()) -> {ok, pid()} | {error, term()}.
start_link(Track, Encoder) ->
    start_link(Track, Encoder, "playout").

-spec start_link(track(), pid() | atom(), string()) -> {ok, pid()} | {error, term()}.
start_link(Track, Encoder, Name) ->
    %% Linked, so the queue sees a crash; a decoder that FAILS stops with
    %% an error reason, which the queue treats as a finished track
    %% (playout_queue's handle_info catches the EXIT), not as its own end.
    gen_server:start_link(?MODULE, {Track, Encoder, Name}, []).

-spec current() -> track() | undefined.
current() ->
    current("playout").

-spec current(string()) -> track() | undefined.
current(Name) ->
    case whereis(playing_name(Name)) of
        undefined -> undefined;
        P -> gen_server:call(P, current, 500)
    end.

playing_name("playout") -> playout_decoder_current;
playing_name(Name) -> list_to_atom("playout_decoder_current_" ++ Name).

init({#{ref := Ref} = Track, Encoder, Name}) ->
    Path = case playout_zip:is_ref(Ref) of
               true -> case playout_zip:extract(Ref) of {ok, P} -> P; {error, R} -> exit({decoder_failed, R}) end;
               false -> Ref
           end,
    case playout_audio:open_decoder(Path) of
        {ok, Port} ->
            try register(playing_name(Name), self()) catch error:_ -> ok end,
            %% From now on the stream is this track, not silence.
            feed(Encoder, {feeding, true}),
            {ok, #{track => Track, port => Port, encoder => Encoder}};
        {error, Reason} ->
            {stop, {decoder_failed, Reason}}
    end;
init(_) ->
    {stop, badarg}.

handle_call(current, _From, S) -> {reply, maps:get(track, S), S};
handle_call(_Request, _From, S) -> {reply, ok, S}.

handle_cast(skip, S) ->
    handle_info(skip, S);
handle_cast(_Msg, S) -> {noreply, S}.

%% ffmpeg's -re paces the output in real time, so data arrives at about
%% the stream rate; every chunk is forwarded as it comes. Port data is
%% matched here, in its own clause: a receive inside a timeout handler
%% would race the mailbox and lose chunks to the catch-all.
handle_info({Port, {data, Data}}, #{port := Port} = S) ->
    ok = feed(maps:get(encoder, S), {pcm, Data}),
    {noreply, S};
handle_info({Port, eof}, #{port := Port} = S) ->
    {stop, normal, S};
handle_info({Port, {exit_status, 0}}, #{port := Port} = S) ->
    %% ffmpeg exits 0 at the end of the file: the track is done.
    {stop, normal, S};
handle_info({Port, {exit_status, Status}}, #{port := Port} = S) ->
    {stop, {decoder_failed, {ffmpeg_exit, Status}}, S};
handle_info(skip, #{encoder := Encoder} = S) ->
    case playout_env:get(crossfade_ms, 0) of
        0 -> ok;
        _ -> gen_server:cast(Encoder, discard_tail)
    end,
    {stop, normal, S};
handle_info(_Info, S) ->
    {noreply, S}.

terminate(Reason, #{track := T, port := Port, encoder := Encoder}) ->
    playout_audio:close(Port),
    %% The queue links to this process and moves on when it exits.
    _ = feed(Encoder, idle),
    case Reason of
        normal -> report(T, solved);
        _ ->
            logger:warning("playout: cannot play ~ts: ~p", [maps:get(title, T), Reason]),
            report(T, Reason)
    end;
terminate(_Reason, _) -> ok.

%% Tell the store, by message, how this track ended. A message to a
%% name, never a call: playout depends on nothing in ice_ext, and a
%% station without the store simply never hears.
report(#{ref := Ref}, Outcome) ->
    case whereis(ice_playlists_store) of
        undefined -> ok;
        Pid -> Pid ! {problem, Ref, Outcome}
    end.

%% Both paths are casts, which is what the encoder's handlers expect.
feed(playout_encoder, {feeding, On}) -> playout_encoder:feeding(On);
feed(playout_encoder, {pcm, Data}) -> playout_encoder:pcm(Data);
feed(playout_encoder, idle) -> playout_encoder:idle();
feed(Pid, {feeding, On}) when is_pid(Pid) -> playout_encoder:feeding(Pid, On);
feed(Pid, {pcm, Data}) when is_pid(Pid) -> playout_encoder:pcm(Pid, Data);
feed(Pid, idle) when is_pid(Pid) -> playout_encoder:idle(Pid).
