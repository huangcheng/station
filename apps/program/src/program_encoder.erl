%%%-------------------------------------------------------------------
%% @doc One continuous MP3 encoder for the life of the stream. PCM from
%% whichever track is playing is written to ffmpeg and the MP3 frames
%% come out to every subscriber. With no decoder running the encoder is
%% fed silence at the stream's pace, so the mount never goes idle.
%% @end
%%%-------------------------------------------------------------------
-module(program_encoder).

-behaviour(gen_server).

-export([start_link/0, subscribe/1, pcm/1, idle/0, feeding/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(SERVER, ?MODULE).
-define(TICK_MS, 50).

-record(state, {
    port :: port() | undefined,
    subscribers = [] :: [pid()],
    %% true while a decoder is feeding PCM; then no silence is mixed in.
    fed = false :: boolean()
}).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?SERVER}, ?MODULE, [], []).

%% Pid receives {mp3, Bytes} for every frame the encoder produces.
-spec subscribe(pid()) -> ok.
subscribe(Pid) ->
    gen_server:cast(?SERVER, {subscribe, Pid}).

%% PCM from the decoder.
-spec pcm(binary()) -> ok.
pcm(Bytes) ->
    gen_server:cast(?SERVER, {pcm, Bytes}).

%% No decoder is feeding the encoder: silence until one does.
-spec idle() -> ok.
idle() ->
    gen_server:cast(?SERVER, {feeding, false}).

-spec feeding(boolean()) -> ok.
feeding(On) ->
    gen_server:cast(?SERVER, {feeding, On}).

init([]) ->
    process_flag(trap_exit, true),
    Bitrate = program_env:get(bitrate, 192),
    case program_audio:open_encoder(Bitrate) of
        {ok, Port} ->
            {ok, #state{port = Port}, ?TICK_MS};
        {error, Reason} ->
            {stop, {encoder_failed, Reason}}
    end.

handle_call(ticks, _From, S) -> {reply, ok, S, ?TICK_MS};
handle_call(_Request, _From, S) -> {reply, ok, S, ?TICK_MS}.

%% Every handler returns the tick: a gen_server that answers {noreply, S}
%% with no timeout cancels the one set by init, and the silence would
%% stop after the first cast.
handle_cast({subscribe, Pid}, #state{subscribers = Subs} = S) ->
    erlang:monitor(process, Pid),
    {noreply, S#state{subscribers = lists:usort([Pid | Subs])}, ?TICK_MS};
handle_cast({pcm, Bytes}, #state{port = Port} = S) ->
    ok = feed(Port, Bytes),
    {noreply, S#state{fed = true}, ?TICK_MS};
handle_cast({feeding, On}, S) ->
    {noreply, S#state{fed = On}, ?TICK_MS};
handle_cast(_Msg, S) -> {noreply, S, ?TICK_MS}.

handle_info(timeout, #state{port = Port, fed = Fed} = S) ->
    %% The decoder paces itself in real time; when it is not running,
    %% keep the stream alive with zero PCM at the same rate.
    S1 = case Fed of
             true -> S;
             false -> ok = feed(Port, silence()), S
         end,
    {noreply, S1, ?TICK_MS};
handle_info({Port, {data, Data}}, #state{port = Port, subscribers = Subs} = S) ->
    [P ! {mp3, Data} || P <- Subs, is_process_alive(P)],
    {noreply, S, ?TICK_MS};
handle_info({Port, closed}, #state{port = Port} = S) ->
    {stop, {encoder_closed, S}, S};
handle_info({'DOWN', _, process, Pid, _}, #state{subscribers = Subs} = S) ->
    {noreply, S#state{subscribers = lists:delete(Pid, Subs)}, ?TICK_MS};
handle_info(_Info, S) -> {noreply, S, ?TICK_MS}.

terminate(_Reason, #state{port = Port}) ->
    program_audio:close(Port),
    ok.

code_change(_OldVsn, S, _Extra) -> {ok, S}.

feed(Port, Bytes) ->
    try port_command(Port, Bytes, [nosuspend]), ok
    catch error:_ -> ok end.

%% One tick of zero PCM.
silence() ->
    binary:copy(<<0>>, program_audio:pcm_bytes_per_sec() * ?TICK_MS div 1000).
