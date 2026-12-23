%%%-------------------------------------------------------------------
%% @doc One short-lived process per track: opens ffmpeg on the file (or
%% the extracted zip member), reads PCM at real-time pace and hands it to
%% the encoder. Exits normally at the end of the track; on skip it exits
%% at once. A file ffmpeg cannot decode exits {decoder_failed, Reason}.
%% @end
%%%-------------------------------------------------------------------
-module(playout_decoder).

-export([start_link/1, current/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).


-type track() :: #{ref := string(), title := string(), kind := file | zip_member}.

%% Start playing Track now. The caller is told {track_done, self()} when
%% the track ends or is skipped.
-spec start_link(track()) -> {ok, pid()} | {error, term()}.
start_link(Track) ->
    %% Linked, so the queue sees a crash; a decoder that FAILS stops with
    %% an error reason, which the queue treats as a finished track
    %% (playout_queue's handle_info catches the EXIT), not as its own end.
    gen_server:start_link(?MODULE, Track, []).

-spec current() -> track() | undefined.
current() ->
    case whereis(playout_decoder_current) of
        undefined -> undefined;
        P -> gen_server:call(P, current, 500)
    end.

init(#{ref := Ref} = Track) ->
    Path = case playout_zip:is_ref(Ref) of
               true -> case playout_zip:extract(Ref) of {ok, P} -> P; {error, R} -> exit({decoder_failed, R}) end;
               false -> Ref
           end,
    case playout_audio:open_decoder(Path) of
        {ok, Port} ->
            try register(playout_decoder_current, self()) catch error:_ -> ok end,
            %% From now on the stream is this track, not silence.
            playout_encoder:feeding(true),
            {ok, #{track => Track, port => Port}};
        {error, Reason} ->
            {stop, {decoder_failed, Reason}}
    end.

handle_call(current, _From, S) -> {reply, maps:get(track, S), S};
handle_call(_Request, _From, S) -> {reply, ok, S}.

handle_cast(skip, S) ->
    {stop, normal, S};
handle_cast(_Msg, S) -> {noreply, S}.

%% ffmpeg's -re paces the output in real time, so data arrives at about
%% the stream rate; every chunk is forwarded as it comes. Port data is
%% matched here, in its own clause: a receive inside a timeout handler
%% would race the mailbox and lose chunks to the catch-all.
handle_info({Port, {data, Data}}, #{port := Port} = S) ->
    ok = playout_encoder:pcm(Data),
    {noreply, S};
handle_info({Port, eof}, #{port := Port} = S) ->
    {stop, normal, S};
handle_info({Port, {exit_status, 0}}, #{port := Port} = S) ->
    %% ffmpeg exits 0 at the end of the file: the track is done.
    {stop, normal, S};
handle_info({Port, {exit_status, Status}}, #{port := Port} = S) ->
    {stop, {decoder_failed, {ffmpeg_exit, Status}}, S};
handle_info(skip, S) ->
    {stop, normal, S};
handle_info(_Info, S) ->
    {noreply, S}.

terminate(Reason, #{track := T, port := Port}) ->
    playout_audio:close(Port),
    %% The queue links to this process and moves on when it exits.
    playout_encoder:idle(),
    case Reason of
        normal -> ok;
        _ -> logger:warning("playout: cannot play ~ts: ~p", [maps:get(title, T), Reason])
    end;
terminate(_Reason, _) -> ok.
