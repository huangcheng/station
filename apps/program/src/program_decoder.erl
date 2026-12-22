%%%-------------------------------------------------------------------
%% @doc One short-lived process per track: opens ffmpeg on the file (or
%% the extracted zip member), reads PCM at real-time pace and hands it to
%% the encoder. Exits normally at the end of the track; on skip it exits
%% at once. A file ffmpeg cannot decode exits {decoder_failed, Reason}.
%% @end
%%%-------------------------------------------------------------------
-module(program_decoder).

-export([start_link/1, current/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-define(TICK_MS, 50).

-type track() :: #{ref := string(), title := string(), kind := file | zip_member}.

%% Start playing Track now. The caller is told {track_done, self()} when
%% the track ends or is skipped.
-spec start_link(track()) -> {ok, pid()} | {error, term()}.
start_link(Track) ->
    gen_server:start_link(?MODULE, Track, []).

-spec current() -> track() | undefined.
current() ->
    case whereis(program_decoder_current) of
        undefined -> undefined;
        P -> gen_server:call(P, current, 500)
    end.

init(#{ref := Ref} = Track) ->
    Path = case program_zip:is_ref(Ref) of
               true -> case program_zip:extract(Ref) of {ok, P} -> P; {error, R} -> exit({decoder_failed, R}) end;
               false -> Ref
           end,
    case program_audio:open_decoder(Path) of
        {ok, Port} ->
            try register(program_decoder_current, self()) catch error:_ -> ok end,
            {ok, #{track => Track, port => Port}, ?TICK_MS};
        {error, Reason} ->
            {stop, {decoder_failed, Reason}}
    end.

handle_call(current, _From, S) -> {reply, maps:get(track, S), S};
handle_call(_Request, _From, S) -> {reply, ok, S}.

handle_cast(skip, S) ->
    {stop, normal, S};
handle_cast(_Msg, S) -> {noreply, S}.

handle_info(timeout, #{port := Port} = S) ->
    N = program_audio:pcm_bytes_per_sec() * ?TICK_MS div 1000,
    case read(Port, N) of
        {ok, Data} ->
            ok = program_encoder:pcm(Data),
            {noreply, S, ?TICK_MS};
        eof ->
            {stop, normal, S};
        {exit, Status} ->
            {stop, {decoder_failed, {ffmpeg_exit, Status}}, S};
        empty ->
            {noreply, S, ?TICK_MS}
    end;
handle_info(skip, S) ->
    {stop, normal, S};
handle_info(_Info, S) -> {noreply, S, ?TICK_MS}.

terminate(_Reason, #{port := Port}) -> program_audio:close(Port);
terminate(_Reason, _) -> ok.


%% One tick of PCM: whatever the port has, bounded by one tick's worth
%% so a fast start cannot flood the encoder. -re paces ffmpeg in real
%% time, so this stays close to N on average.
read(Port, N) ->
    receive
        {Port, {data, Data}} when byte_size(Data) > N ->
            Rest = binary:part(Data, N, byte_size(Data) - N),
            self() ! {Port, {data, Rest}},
            {ok, binary:part(Data, 0, N)};
        {Port, {data, Data}} ->
            {ok, Data};
        {Port, eof} ->
            eof;
        {Port, {exit_status, Status}} ->
            {exit, Status}
    after ?TICK_MS ->
        empty
    end.
