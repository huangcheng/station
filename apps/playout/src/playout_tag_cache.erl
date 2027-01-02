%% A disposable index of successful probes. Paths always come from a
%% fresh directory walk. The index can never add a file to the catalog.
-module(playout_tag_cache).

-include_lib("kernel/include/file.hrl").

-export([lookup/4, load/1, save/2]).

-spec lookup(string(), #file_info{}, map(), map()) -> {map(), map()}.
lookup(Path, Info, Cache, Next) ->
    Stamp = {Info#file_info.major_device, Info#file_info.inode, Info#file_info.size,
             Info#file_info.mtime, Info#file_info.ctime},
    case maps:get(Path, Cache, undefined) of
        {Stamp, Tags} when is_map(Tags) -> {Tags, Next#{Path => {Stamp, Tags}}};
        _ ->
            %% Stat timestamps have second resolution. Never freeze a file
            %% that can still change in the same timestamp bucket.
            Now = erlang:system_time(second),
            case playout_audio:probe_tags(Path) of
                {ok, Tags} when Info#file_info.mtime < Now, Info#file_info.ctime < Now ->
                    {Tags, Next#{Path => {Stamp, Tags}}};
                {ok, Tags} -> {Tags, Next};
                error -> {#{}, Next}
            end
    end.

-spec load(file:filename() | undefined) -> map().
load(undefined) -> #{};
load(Dir) ->
    case file:read_file(path(Dir)) of
        {ok, <<"STAG1", Crc:32, Bytes/binary>>} ->
            try erlang:crc32(Bytes) =:= Crc andalso binary_to_term(Bytes, [safe]) of
                Index when is_map(Index) -> Index;
                _ -> #{}
            catch error:badarg -> #{}
            end;
        _ -> #{}
    end.

-spec save(file:filename() | undefined, map()) -> ok.
save(undefined, _) -> ok;
save(Dir, Cache) ->
    File = path(Dir),
    Temp = File ++ ".tmp",
    Bytes = term_to_binary(Cache),
    Data = [<<"STAG1", (erlang:crc32(Bytes)):32>>, Bytes],
    Result = case file:write_file(Temp, Data, [raw, binary, sync]) of
                 ok -> file:rename(Temp, File);
                 Error -> Error
             end,
    case Result of
        ok -> ok;
        {error, Reason} ->
            logger:warning("playout: cannot persist tag cache (~p)", [Reason])
    end.

path(Dir) -> filename:join(Dir, "playout-tags.cache").
