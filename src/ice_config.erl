%%%-------------------------------------------------------------------
%% @doc icecast.xml configuration. Parsed once into a record and held in a
%% public ETS table so every connection process reads without a call.
%% Task 2 grows this into the full config; Task 1 only needs it to boot.
%% @end
%%%-------------------------------------------------------------------
-module(ice_config).

-include_lib("xmerl/include/xmerl.hrl").



-export([load/1, reload/0, get/0, get/1, get/2]).
-export_type([config/0]).
-type key() :: atom().

-record(ice_config, {
    path :: file:filename(),
    hostname = "localhost" :: string(),
    location = "Earth" :: string(),
    admin = "" :: string(),
    limits = #{} :: map(),
    auth = #{} :: map(),
    logging = #{} :: map(),
    paths = #{} :: map()
}).

-type config() :: #ice_config{}.



-define(TABLE, ice_config).

%% Load and validate a config file. On any error the previous config stays.
-spec load(file:filename()) -> ok | {error, term()}.
load(Path) ->
    try parse(Path) of
        Config ->
            store(Config),
            ok
    catch
        throw:Reason -> {error, Reason};
        error:Reason -> {error, {parse_failed, Reason}}
    end.

-spec reload() -> ok | {error, term()}.
reload() ->
    #ice_config{path = Path} = get(),
    load(Path).

-spec get() -> config().
get() ->
    [{_, Config}] = ets:lookup(?TABLE, config),
    Config.

-spec get(key()) -> term().
get(Key) when is_atom(Key) ->
    element(record_index(Key), get()).

-spec get(key(), term()) -> term().
get(Key, Default) ->
    try get(Key) catch _:_ -> Default end.

%% ------------------------------------------------------------------

parse(Path) ->
    case file:read_file(Path) of
        {ok, Bin} ->
            {Root, _} = xmerl_scan:string(binary_to_list(Bin), [{space, normalize}]),
            Config = lists:foldl(fun fold_root/2, #ice_config{path = Path}, children(Root)),
            paths_defaults(logging_defaults(limits_defaults(Config)));
        {error, Reason} ->
            throw({read_failed, Reason})
    end.

fold_root(#xmlElement{name = hostname, content = C}, S) ->
    S#ice_config{hostname = text(C)};
fold_root(#xmlElement{name = location, content = C}, S) ->
    S#ice_config{location = text(C)};
fold_root(#xmlElement{name = admin, content = C}, S) ->
    S#ice_config{admin = text(C)};
fold_root(#xmlElement{name = 'source-password', content = C}, S) ->
    auth(S, source_password, text(C));
fold_root(#xmlElement{name = 'relay-password', content = C}, S) ->
    auth(S, relay_password, text(C));
fold_root(#xmlElement{name = 'admin-password', content = C}, S) ->
    auth(S, admin_password, text(C));
fold_root(#xmlElement{name = 'admin-user', content = C}, S) ->
    auth(S, admin_user, text(C));
fold_root(#xmlElement{name = authentication, content = C}, S) ->
    lists:foldl(fun fold_auth/2, S, elements(C));
fold_root(#xmlElement{name = limits, content = C}, S) ->
    S#ice_config{limits = kv(C)};
fold_root(#xmlElement{name = logging, content = C}, S) ->
    S#ice_config{logging = kv(C)};
fold_root(#xmlElement{name = paths, content = C}, S) ->
    S#ice_config{paths = kv(C)};
fold_root(#xmlElement{name = Name}, S) ->
    %% Task 2 covers the remaining elements; until then tolerate them.
    ice_log:warning("config: ignoring element ~ts until Task 2", [Name]),
    S.

fold_auth(#xmlElement{name = 'source-password', content = C}, S) ->
    auth(S, source_password, text(C));
fold_auth(#xmlElement{name = 'relay-password', content = C}, S) ->
    auth(S, relay_password, text(C));
fold_auth(#xmlElement{name = 'admin-user', content = C}, S) ->
    auth(S, admin_user, text(C));
fold_auth(#xmlElement{name = 'admin-password', content = C}, S) ->
    auth(S, admin_password, text(C));
fold_auth(#xmlElement{}, S) ->
    S.

auth(S, Key, Value) ->
    S#ice_config{auth = maps:put(Key, Value, S#ice_config.auth)}.

limits_defaults(S) ->
    Defaults = #{clients => 100, sources => 2, queue_size => 102400, client_timeout => 30,
                 header_timeout => 15, source_timeout => 10, burst_size => 65536},
    S#ice_config{limits = maps:merge(Defaults, S#ice_config.limits)}.

logging_defaults(S) ->
    Defaults = #{accesslog => "access.log", errorlog => "error.log", loglevel => 4,
                 logsize => 0, logarchive => false},
    S#ice_config{logging = maps:merge(Defaults, S#ice_config.logging)}.

paths_defaults(S) ->
    Defaults = #{logdir => "./logs", webroot => "./web", adminroot => "./admin"},
    S#ice_config{paths = maps:merge(Defaults, S#ice_config.paths)}.

store(Config) ->
    case ets:info(?TABLE) of
        undefined ->
            ets:new(?TABLE, [named_table, public, {read_concurrency, true}]);
        _ ->
            ok
    end,
    ets:insert(?TABLE, {config, Config}).

record_index(hostname) -> 3;
record_index(location) -> 4;
record_index(admin) -> 5;
record_index(limits) -> 6;
record_index(auth) -> 7;
record_index(logging) -> 8;
record_index(paths) -> 9;
record_index(Key) -> error({unknown_config_key, Key}).

%% ------------------------------------------------------------------
%% XML helpers
%% ------------------------------------------------------------------

children(#xmlElement{content = C}) -> C.

%% Child elements only, dropping whitespace text nodes.
elements(C) ->
    [E || #xmlElement{} = E <- C].

text([#xmlText{value = V} | _]) -> V;
text(_) -> "".

%% Tag -> value pairs for a block's children. Hyphens become underscores.
kv(C) ->
    maps:from_list([{tag_to_atom(N), text(Content)}
                    || #xmlElement{name = N, content = Content} <- C]).

tag_to_atom(Name) ->
    list_to_atom(lists:flatten(string:replace(atom_to_list(Name), "-", "_", all))).
