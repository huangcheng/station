%%%-------------------------------------------------------------------
%% @doc Error, access and playlist logs as plain files, level-filtered,
%% size-rotated, reopenable (SIGHUP). One gen_server so writes are serial
%% and rotation never races.
%% @end
%%%-------------------------------------------------------------------
-module(ice_log).

-behaviour(gen_server).

-compile({no_auto_import, [error/1, error/2]}).

-export([start_link/1, open/1, reopen/0, close/0, code_change/3]).
-export([error/2, warning/2, info/2, debug/2, access/2, playlist/2]).
-export([error/1, warning/1, info/1, debug/1, access/1, playlist/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-define(SERVER, ?MODULE).
-define(ERROR, 1).
-define(WARNING, 2).
-define(INFO, 3).
-define(DEBUG, 4).

-record(fd, {
    path :: file:filename(),
    handle :: file:fd() | undefined
}).

-record(state, {
    dir :: file:filename(),
    level :: 1..4,
    size_kb :: non_neg_integer(),
    archive :: boolean(),
    error :: #fd{} | undefined,
    access :: #fd{} | undefined,
    playlist :: #fd{} | undefined
}).

%% Start with the merged <logging> + <paths> settings:
%% #{logdir, loglevel, logsize, logarchive, errorlog, accesslog, playlistlog}
-spec start_link(map()) -> {ok, pid()} | {error, term()}.
start_link(Logging) ->
    gen_server:start_link({local, ?SERVER}, ?MODULE, Logging, []).

%% Replace the open files (config reload). Keeps the process.
-spec open(map()) -> ok.
open(Logging) ->
    gen_server:call(?SERVER, {open, Logging}).

-spec reopen() -> ok.
reopen() ->
    gen_server:call(?SERVER, reopen).

-spec close() -> ok.
close() ->
    gen_server:call(?SERVER, close).

%% ------------------------------------------------------------------

error(Fmt) -> error(Fmt, []).
error(Fmt, Args) -> log(?ERROR, Fmt, Args).

warning(Fmt) -> warning(Fmt, []).
warning(Fmt, Args) -> log(?WARNING, Fmt, Args).

info(Fmt) -> info(Fmt, []).
info(Fmt, Args) -> log(?INFO, Fmt, Args).

debug(Fmt) -> debug(Fmt, []).
debug(Fmt, Args) -> log(?DEBUG, Fmt, Args).

access(Fmt) -> access(Fmt, []).
access(Fmt, Args) -> write(access, line(Fmt, Args)).

playlist(Fmt) -> playlist(Fmt, []).
playlist(Fmt, Args) -> write(playlist, line(Fmt, Args)).

%% A format string with ~ is expanded; anything else is written verbatim.
line(Fmt, Args) ->
    case is_list(Fmt) andalso lists:member($~, Fmt) of
        true -> io_lib:format(Fmt, Args);
        false -> Fmt
    end.

log(Level, Fmt, Args) ->
    %% Synchronous: a caller that logs then reads the file must see the line.
    call({write, error, {level, Level, line(Fmt, Args)}}).

write(Which, Line) ->
    call({write, Which, Line}).

call(Msg) ->
    case whereis(?SERVER) of
        undefined -> ok;
        Pid -> gen_server:call(Pid, Msg)
    end.

%% ------------------------------------------------------------------

init(Logging) ->
    process_flag(trap_exit, true),
    {ok, open_all(Logging)}.

handle_call({open, Logging}, _From, State) ->
    close_all(State),
    {reply, ok, open_all(Logging)};
handle_call(reopen, _From, State) ->
    Logging = logging_of(State),
    close_all(State),
    {reply, ok, open_all(Logging)};
handle_call(close, _From, State) ->
    close_all(State),
    {reply, ok, State#state{error = undefined, access = undefined, playlist = undefined}};
handle_call({write, error, {level, Level, _}}, _From, #state{level = Min} = State) when Level > Min ->
    {reply, ok, State};
handle_call({write, error, {level, Level, Line}}, _From, State) ->
    {_, State1} = write_fd(error, State, [level_tag(Level), Line]),
    {reply, ok, State1};
handle_call({write, Which, Line}, _From, State) ->
    {_, State1} = write_fd(Which, State, Line),
    {reply, ok, State1};
handle_call(_Request, _From, State) ->
    {reply, ok, State}.

handle_cast({write, error, {level, Level, _}}, #state{level = Min} = State) when Level > Min ->
    {noreply, State};
handle_cast({write, error, {level, Level, Line}}, State) ->
    {_, State1} = write_fd(error, State, [level_tag(Level), Line]),
    {noreply, State1};
handle_cast({write, access, Line}, State) ->
    {_Fd, State1} = write_fd(access, State, Line),
    {noreply, State1};
handle_cast({write, playlist, Line}, State) ->
    {_Fd, State1} = write_fd(playlist, State, Line),
    {noreply, State1};
handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, State) ->
    close_all(State),
    ok.

%% ------------------------------------------------------------------

open_all(Logging) ->
    Dir = maps:get(logdir, Logging, "./logs"),
    ok = filelib:ensure_dir(filename:join(Dir, "x")),
    #state{
        dir = Dir,
        level = level(maps:get(loglevel, Logging, 4)),
        size_kb = to_int(maps:get(logsize, Logging, 0)),
        archive = flag(maps:get(logarchive, Logging, "0")),
        error = open_fd(Dir, maps:get(errorlog, Logging, "error.log")),
        access = open_fd(Dir, maps:get(accesslog, Logging, "access.log")),
        playlist = open_fd(Dir, maps:get(playlistlog, Logging, undefined))
    }.

logging_of(State) ->
    #{logdir => State#state.dir, loglevel => State#state.level, logsize => State#state.size_kb,
      logarchive => State#state.archive,
      errorlog => path_of(State#state.error),
      accesslog => path_of(State#state.access),
      playlistlog => path_of(State#state.playlist)}.

path_of(undefined) -> undefined;
path_of(#fd{path = P}) -> P.

open_fd(_Dir, undefined) -> undefined;
open_fd(Dir, Name) ->
    Path = filename:join(Dir, Name),
    case file:open(Path, [append, raw]) of
        {ok, H} -> #fd{path = Path, handle = H};
        {error, Reason} ->
            error_logger:warning_msg("ice_log: cannot open ~ts: ~p~n", [Path, Reason]),
            #fd{path = Path, handle = undefined}
    end.

close_all(State) ->
    lists:foreach(fun close_fd/1, [State#state.error, State#state.access, State#state.playlist]).

close_fd(undefined) -> ok;
close_fd(#fd{handle = undefined}) -> ok;
close_fd(#fd{handle = H}) ->
    try file:close(H) catch _:_ -> ok end,
    ok.

%% Write Line to the named log, rotating first if the size cap is reached.
%% Returns the (possibly reopened) fd and the updated state.
write_fd(_Which, #state{error = undefined, access = undefined, playlist = undefined} = S, _L) ->
    {undefined, S};
write_fd(error, #state{error = Fd} = S, Line) -> put_fd(S, Fd, Line, fun(F) -> S#state{error = F} end);
write_fd(access, #state{access = Fd} = S, Line) -> put_fd(S, Fd, Line, fun(F) -> S#state{access = F} end);
write_fd(playlist, #state{playlist = Fd} = S, Line) -> put_fd(S, Fd, Line, fun(F) -> S#state{playlist = F} end).

put_fd(S, undefined, _Line, _Set) -> {undefined, S};
put_fd(#state{size_kb = KB, archive = Archive} = S, #fd{path = Path, handle = H} = Fd, Line, Set) ->
    %% A failed write (disk full, a bad handle) drops the line and keeps
    %% the logger alive: a streaming server must not be taken down by its
    %% own log, and the logger has to be there to try the next line. The
    %% failure is reported to the error logger once per fd, not to the
    %% file that just failed.
    case file:write(H, [stamp(), Line, "\n"]) of
        ok ->
            %% Rotate after the write that pushed the file past the cap.
            case rotate(Path, H, KB, Archive) of
                {ok, H1} ->
                    Fd1 = Fd#fd{handle = H1},
                    {Fd1, Set(Fd1)};
                {error, _} ->
                    {Fd, S}
            end;
        {error, Reason} ->
            report_write_failure(Path, Reason),
            {Fd, S}
    end.

%% One error-logger line per path, so a full disk does not flood.
report_write_failure(Path, Reason) ->
    Key = {ice_log_write_failed, Path},
    case erlang:get(Key) of
        Reason -> ok;
        _ ->
            erlang:put(Key, Reason),
            logger:error("log: cannot write ~ts: ~p (further failures to this file are not reported)",
                         [Path, Reason])
    end.

stamp() ->
    {{Y, Mo, D}, {H, Mi, S}} = calendar:local_time(),
    io_lib:format("[~4..0B-~2..0B-~2..0B  ~2..0B:~2..0B:~2..0B] ", [Y, Mo, D, H, Mi, S]).

level_tag(?DEBUG) -> "DEBUG ";
level_tag(?INFO) -> "INFO ";
level_tag(?WARNING) -> "WARN ";
level_tag(?ERROR) -> "ERROR".

level(N) when is_integer(N), N >= ?ERROR, N =< ?DEBUG -> N;
level(_) -> ?DEBUG.

to_int(S) when is_list(S) -> try list_to_integer(S) catch _:_ -> 0 end;
to_int(N) when is_integer(N) -> N.

flag(1) -> true;
flag("1") -> true;
flag("true") -> true;
flag(true) -> true;
flag(_) -> false.

%% KB = 0 disables rotation. Otherwise, once the file is at or past the
%% cap, close it, rename it (.old, or .<timestamp> when archiving) and
%% reopen the original path.
rotate(_Path, H, 0, _Archive) ->
    {ok, H};
rotate(Path, H, KB, Archive) ->
    case file:position(H, cur) of
        {ok, Pos} when Pos >= KB * 1024 ->
            _ = file:close(H),
            Target = case Archive of
                true -> lists:flatten([Path, ".", timestamp_name()]);
                false -> lists:flatten([Path, ".old"])
            end,
            _ = file:rename(Path, Target),
            case file:open(Path, [append, raw]) of
                {ok, NewH} -> {ok, NewH};
                {error, _} -> {error, reopen_failed}
            end;
        _ ->
            {ok, H}
    end.

timestamp_name() ->
    {{Y, Mo, D}, {H, Mi, S}} = calendar:local_time(),
    io_lib:format("~4..0B~2..0B~2..0B~2..0B~2..0B~2..0B", [Y, Mo, D, H, Mi, S]).

%%% Identity: no record state changed in this release.
-spec code_change(term(), term(), term()) -> {ok, term()}.
code_change(_OldVsn, State, _Extra) -> {ok, State}.
