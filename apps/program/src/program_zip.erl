%%%-------------------------------------------------------------------
%% @doc ZIP albums. A member is addressed as "zip:<abs path>!<member>"
%% and extracted to a cache file under $TMPDIR before decoding, with a
%% hard cap on one member so a zip bomb cannot fill the disk.
%% @end
%%%-------------------------------------------------------------------
-module(program_zip).

-include_lib("stdlib/include/zip.hrl").
-include_lib("kernel/include/file.hrl").

-export([members/1, extract/1, ref/2, is_ref/1]).

-define(MAX_MEMBER_BYTES, 512 * 1024 * 1024).
-define(CACHE, "program-cache").

%% The audio members of a zip, in archive order.
-spec members(file:filename()) -> [{string(), non_neg_integer()}].
members(ZipPath) ->
    case zip:list_dir(ZipPath) of
        {ok, Entries} ->
            [{Name, Size}
             || #zip_file{name = Name, info = #file_info{size = Size}} <- Entries,
                program_audio:is_audio(Name)];
        {error, _} ->
            []
    end.

%% The ref for a member.
-spec ref(file:filename(), string()) -> string().
ref(ZipPath, Member) ->
    "zip:" ++ filename:absname(ZipPath) ++ "!" ++ Member.

-spec is_ref(string()) -> boolean().
is_ref("zip:" ++ _) -> true;
is_ref(_) -> false.

%% Extract the member a ref names to a cache file; the same ref always
%% maps to the same file, so a repeated track is extracted once.
-spec extract(string()) -> {ok, file:filename()} | {error, term()}.
extract("zip:" ++ Rest) ->
    [Zip, Member] = binary:split(unicode:characters_to_binary(Rest), <<"!">>),
    case member_size(Zip, Member) of
        {ok, Size} when Size > ?MAX_MEMBER_BYTES ->
            {error, {member_too_large, Size}};
        {ok, _} ->
            Dir = cache_dir(),
            Target = filename:join(Dir, cache_name(Zip, Member)),
            case filelib:is_regular(Target) of
                true -> {ok, Target};
                false ->
                    ok = filelib:ensure_dir(Target),
                    case zip:extract(unicode:characters_to_list(Zip), [{file_list, [unicode:characters_to_list(Member)]},
                                                                      {cwd, Dir}]) of
                        {ok, _} ->
                            %% zip:extract keeps the member's relative path.
                            Extracted = filename:join(Dir, unicode:characters_to_list(Member)),
                            case file:rename(Extracted, Target) of
                                ok -> {ok, Target};
                                E -> E
                            end;
                        E -> E
                    end
            end;
        E ->
            E
    end.

member_size(Zip, Member) ->
    case members(unicode:characters_to_list(Zip)) of
        [] -> {error, {no_such_member, Member}};
        Ms -> case [S || {M, S} <- Ms, unicode:characters_to_binary(M) =:= Member] of
                  [S] -> {ok, S};
                  [] -> {error, {no_such_member, Member}}
              end
    end.

cache_dir() ->
    Dir = filename:join(os:getenv("TMPDIR", "/tmp"), ?CACHE),
    ok = filelib:ensure_dir(filename:join(Dir, "x")),
    Dir.

cache_name(Zip, Member) ->
    <<H:128>> = crypto:hash(md5, <<Zip/binary, "!", Member/binary>>),
    binary_to_list(<<(integer_to_binary(H, 16))/binary, ".audio">>).
