%%%-------------------------------------------------------------------
%% @doc playout's settings: the application env, with PLAYOUT_* variables
%% from the OS environment taking precedence, read once at start.
%% @end
%%%-------------------------------------------------------------------
-module(playout_env).

-compile({no_auto_import, [get/1]}).

-export([import/0, validate/0, get/1, get/2]).

%% OS variable -> application env key -> type
-define(VARS, [{"PLAYOUT_DIR", dir, string},
               {"PLAYOUT_URL", url, string},
               {"PLAYOUT_MOUNT", mount, string},
               {"PLAYOUT_PASSWORD", password, string},
               {"PLAYOUT_ADMIN_PASSWORD", admin_password, string},
               {"PLAYOUT_BITRATE", bitrate, integer},
               {"PLAYOUT_ORDER", order, atom},
               {"PLAYOUT_CROSSFADE_MS", crossfade_ms, integer},
               {"PLAYOUT_NORMALIZE", normalize, integer},
               {"PLAYOUT_SCAN_MS", scan_ms, integer},
               {"PLAYOUT_NAME", name, string},
               {"PLAYOUT_API_PORT", api_port, integer}]).

-spec import() -> ok.
import() ->
    [case os:getenv(Os) of
         false -> ok;
         Value -> application:set_env(playout, Key, convert(Type, Value))
     end || {Os, Key, Type} <- ?VARS],
    ok.

%% dir and password must be set; order must be sorted or shuffle.
-spec validate() -> ok | {error, term()}.
validate() ->
    Checks = [fun() ->
                      Fade = get(crossfade_ms, 0),
                      case is_integer(Fade) andalso Fade >= 0 andalso Fade =< 2000 of
                          true -> ok;
                          false -> {error, invalid_crossfade}
                      end
              end,
              fun() -> case get(normalize, 0) of
                           0 -> ok;
                           1 -> ok;
                           _ -> {error, invalid_normalize}
                       end
              end,
              fun() -> case get(dir) of undefined -> {error, dir_not_set}; _ -> ok end end,
              fun() -> case get(password) of undefined -> {error, password_not_set}; _ -> ok end end,
              fun() -> case lists:member(get(order), [sorted, shuffle]) of true -> ok; false -> {error, {bad_order, get(order)}} end end],
    case [E || {error, E} <- [F() || F <- Checks]] of
        [] -> ok;
        [E | _] -> {error, E}
    end.

%% The value, or undefined when unset (the bare form, not {ok, V}).
-spec get(atom()) -> term().
get(Key) ->
    case application:get_env(playout, Key) of
        {ok, V} -> V;
        undefined -> undefined
    end.

-spec get(atom(), term()) -> term().
get(Key, Default) ->
    case get(Key) of
        undefined -> Default;
        V -> V
    end.

convert(string, V) -> V;
convert(atom, V) -> list_to_atom(V);
convert(integer, V) ->
    case string:to_integer(V) of
        {I, ""} -> I;
        _ -> erlang:error({not_an_integer, V})
    end.
