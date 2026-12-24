%%%-------------------------------------------------------------------
%% @doc The <playlists> config in force: the library roots to scan, the
%% port the playlists API listens on and the directory Mnesia keeps its
%% data in. Written by ice_playlists_hooks on every config load; read by
%% the API, the store and (by message) the scanner.
%% @end
%%%-------------------------------------------------------------------
-module(ice_library).

-export([set_config/1, roots/0, port/0, dir/0, bind/0]).

-define(TABLE, ?MODULE).

-type config() :: #{port => inet:port_number() | undefined,
                    dir => file:filename() | undefined,
                    roots => [file:filename()],
                    bind => inet:ip_address()}.

%% Replace the whole config: a removed root or port must not linger from
%% the previous config.
-spec set_config(config()) -> ok.
set_config(Config) ->
    case ets:info(?TABLE) of
        undefined ->
            _ = ets:new(?TABLE, [named_table, public, set, {read_concurrency, true}]),
            ok;
        _ -> ok
    end,
    ets:insert(?TABLE, {config, Config}),
    ok.

-spec roots() -> [file:filename()].
roots() -> get_from(config, roots, []).

-spec port() -> inet:port_number() | undefined.
port() -> get_from(config, port, undefined).

-spec dir() -> file:filename() | undefined.
dir() -> get_from(config, dir, undefined).

%% The interface the API listens on; loopback when nothing says otherwise.
-spec bind() -> inet:ip_address().
bind() -> get_from(config, bind, {127, 0, 0, 1}).

get_from(Key, Field, Default) ->
    case ets:info(?TABLE) of
        undefined -> Default;
        _ ->
            case ets:lookup(?TABLE, Key) of
                [{_, Config}] -> maps:get(Field, Config, Default);
                [] -> Default
            end
    end.
