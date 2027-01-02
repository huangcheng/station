%%%-------------------------------------------------------------------
%% @doc The ffmpeg ports: one decoder per track clocking out PCM, one
%% continuous encoder turning PCM into MP3 frames a listener can join at
%% any point (no bit reservoir, no Xing header).
%% @end
%%%-------------------------------------------------------------------
-module(playout_audio).

-export([pcm_bytes_per_sec/0, is_audio/1, open_decoder/1, open_encoder/1, close/1, extensions/0, title/1, tags/1, probe_tags/1]).

-define(RATE, 44100).
-define(CHANNELS, 2).
-define(SAMPLE_BYTES, 2).

-define(EXTENSIONS, [".mp3", ".flac", ".wav", ".m4a", ".aac", ".ogg", ".opus"]).

%% s16le stereo at the stream's rate.
-spec pcm_bytes_per_sec() -> pos_integer().
pcm_bytes_per_sec() ->
    ?RATE * ?CHANNELS * ?SAMPLE_BYTES.

-spec extensions() -> [string()].
extensions() ->
    ?EXTENSIONS.

-spec is_audio(string()) -> boolean().
is_audio(Name) ->
    Ext = string:lowercase(filename:extension(Name)),
    lists:member(Ext, ?EXTENSIONS).

pcm_args() ->
    ["-f", "s16le", "-ar", integer_to_list(?RATE), "-ac", integer_to_list(?CHANNELS)].

-spec open_decoder(file:filename()) -> {ok, port()} | {error, term()}.
open_decoder(Path) ->
    %% -re paces the file in real time.
    %% Read the overlap ahead. Otherwise each join would consume an
    %% extra fade interval of wall time, eventually starving listeners.
    Burst = case playout_env:get(crossfade_ms, 0) of
                0 -> [];
                Ms -> ["-readrate_initial_burst", float_to_list(Ms / 1000, [{decimals, 3}])]
            end,
    open(["-re"] ++ Burst ++ ["-i", Path, "-map", "0:a:0"] ++ pcm_args() ++ ["pipe:1"]).

-spec open_encoder(non_neg_integer()) -> {ok, port()} | {error, term()}.
open_encoder(BitrateKbps) ->
    %% Raw input has nothing to probe; keep the encoder from buffering
    %% seconds before the first packet on a quiet stream.
    Normalize = case playout_env:get(normalize, 0) of
                    1 -> ["-af", "dynaudnorm=f=100:g=5:p=0.9:m=8"];
                    _ -> []
                end,
    open(["-probesize", "32", "-analyzeduration", "0"] ++ pcm_args() ++
         ["-i", "pipe:0", "-map", "0:a:0", "-flush_packets", "1"] ++ Normalize ++
         ["-f", "mp3", "-c:a", "libmp3lame", "-b:a", integer_to_list(BitrateKbps) ++ "k",
          "-reservoir", "0", "-write_xing", "0", "-id3v2_version", "0", "pipe:1"]).

open(Args) ->
    case os:find_executable("ffmpeg") of
        false ->
            {error, ffmpeg_not_found};
        Exec ->
            Options = [{args, ["-nostdin", "-hide_banner", "-loglevel", "fatal" | Args]},
                       binary, exit_status, use_stdio, stream],
            try open_port({spawn_executable, unicode:characters_to_binary(Exec)}, Options) of
                Port -> {ok, Port}
            catch
                error:Reason -> {error, Reason}
            end
    end.

-spec close(port() | undefined) -> ok.
close(undefined) -> ok;
close(Port) ->
    %% port_close/1 is synchronous. A {Port, closed} acknowledgement
    %% belongs to the message-based close protocol. Waiting for it here
    %% would delay the next decoder even after a normal FFmpeg exit.
    try port_close(Port) of
        true -> ok
    catch
        error:badarg -> ok  %% Already closed after exit_status.
    end.

%% The tags the library index selects on, read with one short ffprobe per
%% track at scan time. A tag the file lacks, or ffprobe failing, is undefined.
-spec tags(file:filename()) ->
    #{title => string() | undefined, artist => string() | undefined,
      album => string() | undefined, genre => string() | undefined,
      track_no => pos_integer() | undefined}.
tags(Path) ->
    case probe_tags(Path) of
        {ok, Tags} -> Tags;
        error -> blank()
    end.

%% Failed probes are retried on the next scan. A successful probe without
%% tags can be cached, just like a successful probe with tags.
-spec probe_tags(file:filename()) -> {ok, map()} | error.
probe_tags(Path) ->
    case os:find_executable("ffprobe") of
        false -> error;
        Probe ->
            Args = ["-v", "error", "-select_streams", "a:0", "-show_entries",
                    "stream=sample_rate:format_tags=title,artist,album,genre,track",
                    "-of", "default=nw=1", unicode:characters_to_binary(Path)],
            try open_port({spawn_executable, unicode:characters_to_binary(Probe)},
                          [{args, Args}, binary, exit_status, stderr_to_stdout]) of
                Port -> probe(Port, <<>>)
            catch
                error:badarg -> error;
                error:enoent -> error;
                error:eacces -> error;
                error:eagain -> error;
                error:system_limit -> error
            end
    end.

-spec title(file:filename()) -> string() | undefined.
title(Path) ->
    maps:get(title, tags(Path)).

blank() ->
    #{title => undefined, artist => undefined, album => undefined,
      genre => undefined, track_no => undefined}.

%% ffprobe's default output is one "TAG:key=value" per line.
-spec parse_tags(binary() | undefined) -> map().
parse_tags(undefined) -> blank();
parse_tags(Out) ->
    Pairs = [pair(Line) || <<"TAG:", _/binary>> = Line <- binary:split(Out, <<"\n">>, [global])],
    Get = fun(K) -> text(proplists:get_value(K, Pairs)) end,
    Track = case Get("track") of
        undefined -> undefined;
        T -> try list_to_integer(string:trim(T)) of
                 N when N > 0 -> N;
                 _ -> undefined
             catch _:_ -> undefined
             end
    end,
    #{title => Get("title"), artist => Get("artist"), album => Get("album"),
      genre => Get("genre"), track_no => Track}.

-spec pair(binary()) -> {string(), string()} | false.
pair(<<"TAG:", Line/binary>>) ->
    case binary:split(Line, <<"=">>) of
        [K, V] -> {binary_to_list(K), binary_to_list(V)};
        _ -> false
    end.

%% An absent or empty tag reads as undefined, like a file without it.
-spec text(undefined | string()) -> string() | undefined.
text(undefined) -> undefined;
text("") -> undefined;
text(S) -> string:trim(S).

probe(Port, Acc) ->
    receive
        {Port, {data, Data}} -> probe(Port, <<Acc/binary, Data/binary>>);
        {Port, {exit_status, 0}} ->
            %% A partial FLAC can yield exit status zero and a guessed
            %% stream with sample_rate=0. Retry it after the copy completes.
            case re:run(Acc, <<"^sample_rate=[1-9][0-9]*$">>, [multiline, {capture, none}]) of
                match -> {ok, parse_tags(Acc)};
                nomatch -> error
            end;
        {Port, {exit_status, _}} -> error
    after 5000 -> close(Port), error
    end.
