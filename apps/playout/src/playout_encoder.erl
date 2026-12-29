%%%-------------------------------------------------------------------
%% @doc One continuous MP3 encoder for the life of the stream. PCM from
%% whichever track is playing is written to ffmpeg and the MP3 frames
%% come out to every subscriber. With no decoder running the encoder is
%% fed silence at the stream's pace, so the mount never goes idle.
%% @end
%%%-------------------------------------------------------------------
-module(playout_encoder).

-behaviour(gen_server).

-export([start_link/0, start_link/1, subscribe/1, subscribe/2, pcm/1, pcm/2, idle/0, idle/1, feeding/1, feeding/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(SERVER, ?MODULE).
-define(TICK_MS, 50).

-record(state, {
    port :: port() | undefined,
    subscribers = [] :: [pid()],
    %% true while a decoder is feeding PCM; then no silence is mixed in.
    fed = false :: boolean(),
    mix :: map(),
    drain = undefined :: reference() | undefined
}).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?SERVER}, ?MODULE, [], []).

%% An instance's encoder, not registered: the instance holds the pid.
-spec start_link(no_register) -> {ok, pid()} | {error, term()}.
start_link(no_register) ->
    gen_server:start_link(?MODULE, [], []).

%% Pid receives {mp3, Bytes} for every frame the encoder produces.
-spec subscribe(pid()) -> ok.
subscribe(Pid) ->
    gen_server:cast(?SERVER, {subscribe, Pid}).

-spec subscribe(pid(), pid()) -> ok.
subscribe(Encoder, Pid) ->
    gen_server:cast(Encoder, {subscribe, Pid}).

%% PCM from the decoder.
-spec pcm(binary()) -> ok.
pcm(Bytes) ->
    gen_server:cast(?SERVER, {pcm, Bytes}).

-spec pcm(pid(), binary()) -> ok.
pcm(Encoder, Bytes) ->
    gen_server:cast(Encoder, {pcm, Bytes}).

%% No decoder is feeding the encoder: silence until one does.
-spec idle() -> ok.
idle() ->
    gen_server:cast(?SERVER, {feeding, false}).

-spec idle(pid()) -> ok.
idle(Encoder) ->
    gen_server:cast(Encoder, {feeding, false}).

-spec feeding(boolean()) -> ok.
feeding(On) ->
    gen_server:cast(?SERVER, {feeding, On}).

-spec feeding(pid(), boolean()) -> ok.
feeding(Encoder, On) ->
    gen_server:cast(Encoder, {feeding, On}).

init([]) ->
    process_flag(trap_exit, true),
    Bitrate = playout_env:get(bitrate, 192),
    case playout_audio:open_encoder(Bitrate) of
        {ok, Port} ->
            {ok, #state{port = Port, mix = playout_mix:new(playout_env:get(crossfade_ms, 0))}, ?TICK_MS};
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
    {Output, Next} = playout_mix:push(Bytes, S#state.mix),
    ok = feed(Port, Output),
    {noreply, S#state{fed = true, mix = Next, drain = undefined}, ?TICK_MS};
handle_cast({feeding, false}, #state{mix = #{limit := Limit} = Mix} = S) when Limit > 0 ->
    %% Give the next decoder time to open. If the queue empties, release
    %% the held ending and return to normal silence production.
    Ref = erlang:start_timer(300, self(), drain),
    {noreply, S#state{fed = true, mix = playout_mix:boundary(Mix), drain = Ref}, ?TICK_MS};
handle_cast({feeding, true}, #state{drain = Previous} = S) when is_reference(Previous) ->
    %% The queue found another track. FFmpeg can take longer than the
    %% empty-queue grace period to produce its first PCM block. Keep the
    %% ending until then, with a bounded wait for a stalled decoder.
    _ = erlang:cancel_timer(Previous),
    Ref = erlang:start_timer(1500, self(), drain),
    {noreply, S#state{fed = true, drain = Ref}, ?TICK_MS};
handle_cast({feeding, On}, S) ->
    {noreply, S#state{fed = On}, ?TICK_MS};
handle_cast(discard_tail, #state{mix = Mix} = S) ->
    {_, Cleared} = playout_mix:flush(Mix),
    {noreply, S#state{mix = Cleared, drain = undefined}, ?TICK_MS};
handle_cast(_Msg, S) -> {noreply, S, ?TICK_MS}.

handle_info({timeout, Ref, drain}, #state{drain = Ref, port = Port, mix = Mix} = S) ->
    {Ending, Cleared} = playout_mix:flush(Mix),
    ok = feed(Port, Ending),
    {noreply, S#state{mix = Cleared, fed = false, drain = undefined}, ?TICK_MS};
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
    playout_audio:close(Port),
    ok.

code_change(_OldVsn, S, _Extra) -> {ok, S}.

feed(_, <<>>) -> ok;
feed(Port, Bytes) ->
    %% A decoder reads ahead at a track boundary. Wait for FFmpeg to
    %% accept each block: nosuspend can return false on a full pipe
    %% and silently shorten the overlap if the block is discarded.
    true = port_command(Port, Bytes),
    ok.

%% One tick of zero PCM.
silence() ->
    binary:copy(<<0>>, playout_audio:pcm_bytes_per_sec() * ?TICK_MS div 1000).
