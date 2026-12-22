%%%-------------------------------------------------------------------
%% @doc A fallback file in webroot, streamed as a transient mount in a
%% loop: listeners land on it like any other mount, and it repeats until
%% they leave or a real source returns (fallback-override). The file is
%% not timed, as the docs warn.
%% @end
%%%-------------------------------------------------------------------
-module(ice_file_source).

-export([ensure/2, stop/1]).

%% Make sure a mount named Name is streaming Path in a loop. Idempotent.
-spec ensure(binary(), file:filename()) -> {ok, pid()} | {error, term()}.
ensure(Name, Path) ->
    case ice_mount:whereis_mount(Name) of
        undefined ->
            case file:read_file(Path) of
                {ok, Bytes} ->
                    Props = #{<<"content-type">> => content_type(Path),
                              <<"ice-name">> => Name,
                              <<"user_agent">> => <<"Fallback">>},
                    Self = self(),
                    Pid = spawn(fun() -> loop(Self, Name, Bytes) end),
                    case ice_mount:attach(Name, Pid, Props) of
                        {ok, _} -> {ok, Pid};
                        E -> exit(Pid, kill), E
                    end;
                E ->
                    E
            end;
        Pid ->
            {ok, Pid}
    end.

-spec stop(binary()) -> ok.
stop(Name) ->
    case ice_mount:whereis_mount(Name) of
        undefined -> ok;
        P -> gen_server:stop(P, shutdown, infinity)
    end.

%% Push the file's bytes on a wall-clock pace so listeners are not
%% flooded; repeat until the mount is gone. The mount only registers once
%% attach returns, so wait for it before the first push.
loop(_Parent, Name, Bytes) ->
    Chunk = 4096,
    Pace = 100,                                  %% ms per chunk, ~40 KB/s
    wait_for_mount(Name, 50),
    loop(Name, Bytes, 0, Chunk, Pace).

wait_for_mount(_Name, 0) -> ok;
wait_for_mount(Name, N) ->
    case ice_mount:whereis_mount(Name) of
        undefined -> receive after 20 -> wait_for_mount(Name, N - 1) end;
        _ -> ok
    end.

loop(Name, Bytes, Off, Chunk, Pace) ->
    case ice_mount:whereis_mount(Name) of
        undefined ->
            ok;
        _ ->
            Size = byte_size(Bytes),
            case Size of
                0 ->
                    receive after Pace -> loop(Name, Bytes, 0, Chunk, Pace) end;
                _ ->
                    Piece = binary:part(Bytes, Off, min(Chunk, Size - Off)),
                    ok = ice_mount:push(Name, Piece),
                    Next = case Off + Chunk >= Size of
                        true -> 0;
                        false -> Off + Chunk
                    end,
                    receive after Pace -> loop(Name, Bytes, Next, Chunk, Pace) end
            end
    end.

content_type(Path) ->
    case filename:extension(Path) of
        ".mp3" -> <<"audio/mpeg">>;
        ".ogg" -> <<"application/ogg">>;
        ".opus" -> <<"audio/opus">>;
        ".aac" -> <<"audio/aac">>;
        _ -> <<"application/octet-stream">>
    end.
