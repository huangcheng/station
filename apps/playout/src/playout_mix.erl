%%% Linear overlap of adjacent s16le stereo tracks. Hold at most the last
%%% configured interval, plus a partial frame when a port chunk splits one.
-module(playout_mix).

-export([new/1, push/2, boundary/1, flush/1]).

-type mixer() :: #{limit := non_neg_integer(), tail := binary(),
                   previous := binary(), total := non_neg_integer()}.

-spec new(0..2000) -> mixer().
new(Milliseconds) when is_integer(Milliseconds), Milliseconds >= 0, Milliseconds =< 2000 ->
    Frames = Milliseconds * 44100 div 1000,
    #{limit => Frames * 4, tail => <<>>, previous => <<>>, total => 0}.

-spec push(binary(), mixer()) -> {binary(), mixer()}.
push(Data, #{limit := 0} = S) -> {Data, S};
push(Data, #{tail := Tail, previous := Old, total := Total, limit := Limit} = S) ->
    Input = <<Tail/binary, Data/binary>>,
    Overlap = min(byte_size(Old), byte_size(Input) div 4 * 4),
    <<A:Overlap/binary, Left/binary>> = Old,
    <<B:Overlap/binary, Rest/binary>> = Input,
    Mixed = blend(A, B, Total - byte_size(Old) div 4, Total, <<>>),
    Pass = max(0, byte_size(Rest) div 4 * 4 - Limit),
    <<Output:Pass/binary, Keep/binary>> = Rest,
    {<<Mixed/binary, Output/binary>>, S#{tail => Keep, previous => Left}}.

%% Apply the same weight to both channels of each stereo frame. Each
%% output sample is a convex combination so full-scale PCM cannot clip.
blend(<<>>, <<>>, _, _, Result) -> Result;
blend(<<AL:16/little-signed, AR:16/little-signed, A/binary>>,
      <<BL:16/little-signed, BR:16/little-signed, B/binary>>, I, N, Acc) ->
    In = I + 1,
    Out = N - In,
    L = (AL * Out + BL * In) div N,
    R = (AR * Out + BR * In) div N,
    blend(A, B, In, N, <<Acc/binary, L:16/little-signed, R:16/little-signed>>).

-spec boundary(mixer()) -> mixer().
boundary(#{tail := Tail, previous := Old} = S) ->
    %% A short interlude may fit entirely inside the preceding fade.
    Full = binary:part(Tail, 0, byte_size(Tail) div 4 * 4),
    Last = <<Old/binary, Full/binary>>,
    S#{tail => <<>>, previous => Last, total => byte_size(Last) div 4}.

-spec flush(mixer()) -> {binary(), mixer()}.
flush(#{tail := Tail, previous := Old} = S) ->
    {<<Old/binary, Tail/binary>>, S#{tail => <<>>, previous => <<>>, total => 0}}.
