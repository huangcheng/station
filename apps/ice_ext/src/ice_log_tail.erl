%%%-------------------------------------------------------------------
%% @doc A bounded, safe tail of a text log.
%%
%% The newest lines of a file, newest first, filtered by text and by
%% level. The file is read from its end and never whole: a log can grow
%% without bound, and serving it whole would serve whatever it has grown
%% to. A line holding bytes that are not UTF-8 is returned with each bad
%% byte replaced by U+FFFD, so one bad line does not fail the read.
%% @end
%%%-------------------------------------------------------------------
-module(ice_log_tail).

-export([read/2]).

-include_lib("kernel/include/file.hrl").

%% The most that is read from the end of the file. A line longer than
%% this is cut.
-define(TAIL_BYTES, 1048576).
-define(DEFAULT_LIMIT, 200).
-define(MAX_LIMIT, 1000).

%% Lines of Path, newest first.
%%
%% Query: `q` keeps lines containing that text; `level` keeps lines whose
%% level token is that one (INFO, WARN, ERROR, DEBUG); `limit` is the
%% most lines to return (default 200, at most 1000). A file that cannot
%% be opened is an empty list: an absent log is not an error to a reader.
-spec read(file:filename(), map()) -> [#{text => binary(), level => binary(), at => binary()}].
read(Path, Query) ->
    Limit = clamp(maps:get(limit, Query, ?DEFAULT_LIMIT)),
    Q = maps:get(q, Query, <<>>),
    Level = maps:get(level, Query, <<>>),
    case tail(Path) of
        {ok, Bin} ->
            Lines = [L || L <- split_lines(Bin), Q =:= <<>> orelse binary:match(L, Q) =/= nomatch],
            Rows = [row(L) || L <- Lines],
            Keep = [R || R = #{level := Lv} <- Rows, Level =:= <<>> orelse Lv =:= Level],
            lists:sublist(lists:reverse(Keep), Limit);
        {error, _} ->
            []
    end.

%% The last TAIL_BYTES of the file, with the first partial line dropped
%% when the read did not start at the beginning.
tail(Path) ->
    case file:open(Path, [read, binary, raw]) of
        {ok, Fd} ->
            try
                {ok, #file_info{size = Size}} = file:read_file_info(Fd),
                Offset = max(0, Size - ?TAIL_BYTES),
                {ok, Bin} = file:pread(Fd, Offset, Size - Offset),
                {ok, drop_partial(Offset, Bin)}
            after file:close(Fd)
            end;
        Error ->
            Error
        end.

drop_partial(0, Bin) -> Bin;
drop_partial(_Offset, Bin) ->
    case binary:split(Bin, <<"\n">>) of
        [_First, Rest] -> Rest;
        [_] -> <<>>
    end.

split_lines(Bin) ->
    [L || L <- binary:split(Bin, <<"\n">>, [global]), L =/= <<>>].

clamp(N) when is_integer(N), N > 0 -> min(N, ?MAX_LIMIT);
clamp(_) -> ?DEFAULT_LIMIT.

%% One line as a row: the whole line, its level token and its timestamp.
%% The line is made valid UTF-8 first, so the JSON encoding of it cannot
%% fail on a bad byte.
row(Line) ->
    Text = utf8_safe(Line),
    #{text => Text, level => level_of(Text), at => at_of(Text)}.

%% The token after the bracketed timestamp.
level_of(Text) ->
    case binary:split(Text, <<"] ">>) of
        [_At, Rest] ->
            [Tok | _] = binary:split(Rest, <<" ">>),
            case Tok of
                <<"INFO">> -> Tok;
                <<"WARN">> -> Tok;
                <<"WARNING">> -> <<"WARN">>;
                <<"ERROR">> -> Tok;
                <<"DEBUG">> -> Tok;
                _ -> <<>>
            end;
        _ -> <<>>
    end.

%% The timestamp at the start, as the log writes it, brackets included.
at_of(Text) ->
    %% everything up to the closing bracket; the timestamp holds spaces
    %% of its own
    case binary:split(Text, <<"]">>) of
        [<<$[, _/binary>> = At, _] -> <<At/binary, $]>>;
        _ -> <<>>
    end.

%% Bytes that are not UTF-8 become U+FFFD, one per bad byte; the valid
%% runs either side are kept as they are.
utf8_safe(Bin) -> utf8_safe(Bin, <<>>).

utf8_safe(<<>>, Acc) -> Acc;
utf8_safe(Bin, Acc) ->
    case unicode:characters_to_binary(Bin, utf8) of
        Valid when is_binary(Valid) -> <<Acc/binary, Valid/binary>>;
        {error, Good, Rest} ->
            %% the first byte of Rest is the bad one: replace it and go on
            <<_, Rest1/binary>> = Rest,
            utf8_safe(Rest1, <<Acc/binary, Good/binary, 16#EF, 16#BF, 16#BD>>);
        {incomplete, Good, _Rest} ->
            %% a character cut off at the very end of the buffer: one
            %% replacement, since it is one character
            <<Acc/binary, Good/binary, 16#EF, 16#BF, 16#BD>>
    end.
