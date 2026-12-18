%%%-------------------------------------------------------------------
%% @doc Listener and source authentication. Task 1 of Plan 2 provides the
%% htpasswd user store used by /admin/manageauth; Task 2 adds listener
%% and source checks (htpasswd and URL).
%% @end
%%%-------------------------------------------------------------------
-module(ice_auth).

-export([mount/1, add_user/3, delete_user/2, list_users/1]).

%% The authenticator configured for Mount: {ok, #{type => htpasswd | url, options => map()}}.
-spec mount(binary()) -> {ok, map()} | {error, no_auth}.
mount(Mount) ->
    case ice_config:mount(Mount) of
        {ok, #{authentication := #{type := Type} = A}} when Type =/= <<>> -> {ok, A#{type => list_to_atom(Type)}};
        _ -> {error, no_auth}
    end.

%% Users are "name:md5hex" lines, the format Icecast's htpasswd writes.
read_users(File) ->
    case file:read_file(File) of
        {ok, B} -> [L || L <- binary:split(B, <<"\n">>, [global, trim_all]), L =/= <<>>];
        _ -> []
    end.

write_users(File, Lines) ->
    ok = filelib:ensure_dir(File),
    file:write_file(File, [[L, <<"\n">>] || L <- Lines]).

user_of(Line) ->
    case binary:split(Line, <<":">>) of
        [U, _] -> U;
        _ -> <<>>
    end.

add_user(#{type := htpasswd, options := #{filename := File}}, User, Pass) ->
    Hash = binary_to_hex(crypto:hash(md5, Pass)),
    Keep = [L || L <- read_users(File), user_of(L) =/= User],
    write_users(File, Keep ++ [<<User/binary, ":", Hash/binary>>]);
add_user(_, _, _) ->
    {error, unsupported}.

delete_user(#{type := htpasswd, options := #{filename := File}}, User) ->
    Keep = [L || L <- read_users(File), user_of(L) =/= User],
    write_users(File, Keep);
delete_user(_, _) ->
    {error, unsupported}.

list_users(#{type := htpasswd, options := #{filename := File}}) ->
    [user_of(L) || L <- read_users(File)];
list_users(_) ->
    [].

binary_to_hex(B) ->
    << <<(hex_digit(N div 16)), (hex_digit(N rem 16))>> || <<N:8>> <= B >>.

hex_digit(N) when N < 10 -> $0 + N;
hex_digit(N) -> $a + N - 10.
