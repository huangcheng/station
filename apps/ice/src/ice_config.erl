%%%-------------------------------------------------------------------
%% @doc icecast.xml configuration. Parsed once into a record and held in a
%% public ETS table so every connection process reads without a call.
%% A reload that fails to parse leaves the previous config in place.
%% @end
%%%-------------------------------------------------------------------
-module(ice_config).

-compile({no_auto_import, [get/0, get/1]}).

-include_lib("xmerl/include/xmerl.hrl").

-export([load/1, reload/0, get/0, get/1, get/2, mount/1, path/0]).
-export_type([config/0]).

-type key() :: atom().
-type mount() :: #{atom() => string() | atom()}.

-record(ice_config, {
    path :: file:filename(),
    hostname = "localhost" :: string(),
    location = "Earth" :: string(),
    admin = "" :: string(),
    fileserve = "1" :: string(),
    server_id = "Icecast 2.4.1" :: string(),
    limits = #{} :: map(),
    auth = #{} :: map(),
    directories = [] :: [map()],
    listen_sockets = [] :: [map()],
    http_headers = [] :: [map()],
    mounts = [] :: [mount()],
    paths = #{} :: map(),
    logging = #{} :: map(),
    security = #{chroot => "0"} :: map(),
    master = #{} :: map(),
    relays = [] :: [map()],
    aliases = [] :: [{string(), string()}],
    mp3_metadata_interval = 16000 :: pos_integer(),
    %% <threadpool>: kept for a standard config, read by nothing. The
    %% station has no thread pool to size.
    threadpool_size = 4 :: pos_integer()
}).

-type config() :: #ice_config{}.

-define(TABLE, ice_config).

%% Load and validate a config file. On any error the previous config stays.
-spec load(file:filename()) -> {ok, [iolist()]} | {error, term()}.
load(Path) ->
    erlang:put(ice_config_warnings, []),
    try parse(Path) of
        Config ->
            store(Config),
            %% Extensions re-read what they own from the new config.
            ice_hooks:config_loaded(),
            Warnings = lists:reverse(erlang:get(ice_config_warnings)),
            erase(ice_config_warnings),
            {ok, Warnings}
    catch
        throw:Reason -> erase(ice_config_warnings), {error, Reason};
        %% parse/1 already names the path and size for a document that
        %% does not parse; keep that detail for the caller.
        exit:{parse_failed, _, _, _} = Reason -> erase(ice_config_warnings), {error, Reason};
        error:{parse_failed, _, _, _} = Reason -> erase(ice_config_warnings), {error, Reason};
        exit:Reason -> erase(ice_config_warnings), {error, {parse_failed, Reason}};
        error:Reason -> erase(ice_config_warnings), {error, {parse_failed, Reason}}
    end.

-spec reload() -> ok | {error, term()}.
reload() ->
    load(path()).

-spec path() -> file:filename().
path() ->
    get(path).

-spec get() -> config().
get() ->
    [{_, Config}] = ets:lookup(?TABLE, config),
    Config.

-spec get(key()) -> term().
get(Key) when is_atom(Key) ->
    case ets:member(?TABLE, config) of
        true -> element(record_index(Key), get());
        false -> default(Key)
    end.

-spec get(key(), term()) -> term().
get(Key, Default) ->
    try get(Key) catch _:_ -> Default end.

%% Settings for a mount: the matching type="normal" block, else the
%% type="default" block, else default.
-spec mount(binary() | string()) -> {ok, mount()} | default.
mount(MountName) when is_binary(MountName) ->
    mount(binary_to_list(MountName));
mount(MountName) ->
    case [M || #{mount_type := normal, mount_name := N} = M <- get(mounts), N =:= MountName] of
        [M | _] -> {ok, M};
        [] ->
            case [M || #{mount_type := default} = M <- get(mounts)] of
                [M | _] -> {ok, M};
                [] -> default
            end
    end.

%% ------------------------------------------------------------------

parse(Path) ->
    case file:read_file(Path) of
        {ok, Bin} ->
            %% A document that does not parse is reported with its path and
            %% size: xmerl's own message names neither, and a truncated
            %% read looks the same as a truncated write without them.
            try xmerl_scan:string(binary_to_list(Bin), [{space, normalize}]) of
                {Root, _} = Parsed -> parsed(Path, Parsed)
            catch
                Class:Reason -> throw({parse_failed, Path, byte_size(Bin), Class, Reason})
            end;
        {error, Reason} ->
            throw({read_failed, Path, Reason})
    end.

parsed(Path, {Root, _}) ->
    Config = lists:foldl(fun fold_root/2, #ice_config{path = Path}, elements(Root)),
    validate(paths_defaults(logging_defaults(limits_defaults(Config)))).

validate(#ice_config{limits = L} = S) ->
    #{burst_size := Burst, queue_size := Queue} = L,
    case Burst >= Queue of
        true ->
            warn("config: burst-size (~B) must be smaller than queue-size (~B); "
                 "raising queue-size", [Burst, Queue]),
            S#ice_config{limits = L#{queue_size := Burst + 1}};
        false ->
            S
    end.

fold_root(#xmlElement{name = hostname, content = C}, S) ->
    S#ice_config{hostname = text(C)};
fold_root(#xmlElement{name = location, content = C}, S) ->
    S#ice_config{location = text(C)};
fold_root(#xmlElement{name = admin, content = C}, S) ->
    S#ice_config{admin = text(C)};
fold_root(#xmlElement{name = fileserve, content = C}, S) ->
    S#ice_config{fileserve = text(C)};
fold_root(#xmlElement{name = 'mp3-metadata-interval', content = C}, S) ->
    S#ice_config{mp3_metadata_interval = to_int(text(C))};
fold_root(#xmlElement{name = 'server-id', content = C}, S) ->
    S#ice_config{server_id = text(C)};
fold_root(#xmlElement{name = authentication, content = C}, S) ->
    lists:foldl(fun fold_auth/2, S, elements(C));
fold_root(#xmlElement{name = limits, content = C}, S) ->
    S#ice_config{limits = integers(kv(C))};
fold_root(#xmlElement{name = threadpool, content = C}, S) ->
    S#ice_config{threadpool_size = to_int(text(C), 4)};
fold_root(#xmlElement{name = directory, content = C}, S) ->
    S#ice_config{directories = S#ice_config.directories ++ [integers(kv(C))]};
fold_root(#xmlElement{name = 'listen-socket', content = C}, S) ->
    S#ice_config{listen_sockets = S#ice_config.listen_sockets ++ [listen_socket(kv(C))]};
fold_root(#xmlElement{name = 'http-headers', content = C}, S) ->
    S#ice_config{http_headers = S#ice_config.http_headers ++ headers(C)};
fold_root(#xmlElement{name = mount, attributes = A, content = C}, S) ->
    S#ice_config{mounts = S#ice_config.mounts ++ [mount_block(A, C)]};
fold_root(#xmlElement{name = paths, content = C}, S) ->
    S#ice_config{paths = icecast_ssl_names(kv(C)), aliases = aliases(C)};
fold_root(#xmlElement{name = logging, content = C}, S) ->
    S#ice_config{logging = integers(kv(C))};
fold_root(#xmlElement{name = security, content = C}, S) ->
    S#ice_config{security = security(C)};
fold_root(#xmlElement{name = relay, content = C}, S) ->
    S#ice_config{relays = S#ice_config.relays ++ [integers(kv(C))]};
fold_root(#xmlElement{name = Name, content = C}, S) when
      Name =:= 'master-server'; Name =:= 'master-server-port'; Name =:= 'master-update-interval';
      Name =:= 'master-username'; Name =:= 'master-password'; Name =:= 'relays-on-demand' ->
    S#ice_config{master = maps:put(tag_to_atom(Name), to_int(text(C), text(C)), S#ice_config.master)};
fold_root(#xmlElement{name = Name} = E, S) ->
    %% An extension may own an element the Icecast config does not have;
    %% it parses it and keeps the result itself.
    case [Parse || {N, Parse} <- ice_hooks:config_elements(), N =:= Name] of
        [Parse | _] -> Parse(E), S;
        [] ->
            warn("config: unknown element ~ts ignored", [atom_to_list(Name)]),
            S
    end.

fold_auth(#xmlElement{name = 'source-password', content = C}, S) ->
    auth(S, source_password, text(C));
fold_auth(#xmlElement{name = 'relay-password', content = C}, S) ->
    auth(S, relay_password, text(C));
fold_auth(#xmlElement{name = 'relay-user', content = C}, S) ->
    auth(S, relay_user, text(C));
fold_auth(#xmlElement{name = 'admin-user', content = C}, S) ->
    auth(S, admin_user, text(C));
fold_auth(#xmlElement{name = 'admin-password', content = C}, S) ->
    auth(S, admin_password, text(C));
fold_auth(#xmlElement{name = Name}, S) ->
    warn("config: unknown authentication element ~ts ignored", [atom_to_list(Name)]),
    S.

auth(S, Key, Value) ->
    S#ice_config{auth = maps:put(Key, Value, S#ice_config.auth)}.

%% <listen-socket>: port must be an integer; tls and shoutcast-mount are kept.
listen_socket(M) ->
    %% Icecast's element is <ssl>; tls is the name the listener reads.
    %% Both are accepted, and an explicit tls wins.
    %% Both names stay: a hook reading listen_sockets may look for ssl.
    M1 = case {maps:is_key(tls, M), maps:find(ssl, M)} of
             {false, {ok, Ssl}} -> M#{tls => Ssl};
             _ -> M
         end,
    M2 = M1#{port => to_int(maps:get(port, M1, "8000"))},
    %% <so-sndbuf> is a socket's setting, kept as an integer and read by
    %% nothing: OTP manages its own buffers.
    case maps:take(so_sndbuf, M2) of
        {Buf, Without} ->
            case to_int(Buf, undefined) of
                undefined -> Without;
                N -> Without#{so_sndbuf => N}
            end;
        error -> M2
    end.

%% <mount>: type attribute (default "normal"); <authentication> becomes a
%% map #{type => string(), options => #{name => value}}; <http-headers> a list.
mount_block(Attrs, Content) ->
    %% mount_type is the block's own attribute; type stays free for the
    %% <type> child (MIME type) the docs define.
    Kind = case attr(Attrs, type, "normal") of
        "default" -> default;
        _ -> normal
    end,
    lists:foldl(fun fold_mount/2, #{mount_type => Kind}, elements(Content)).

fold_mount(#xmlElement{name = authentication, attributes = A, content = C}, M) ->
    %% type is an attribute per the docs; a <type> child is accepted too.
    Type = case attr(A, type, undefined) of
        undefined -> child_text(#xmlElement{name = authentication, content = C}, type);
        T -> T
    end,
    Options = maps:from_list([{list_to_atom(attr(O, name, child_text(Opt, name))),
                              attr(O, value, child_text(Opt, value))}
                              || #xmlElement{name = option, attributes = O} = Opt <- elements(C)]),
    M#{authentication => #{type => Type, options => Options}};
fold_mount(#xmlElement{name = 'http-headers', content = C}, M) ->
    M#{http_headers => headers(C)};
fold_mount(#xmlElement{name = Name, content = C}, M) ->
    M#{tag_to_atom(Name) => text(C)}.

%% Icecast names its TLS files <ssl-certificate> and
%% <ssl-allowed-ciphers>; the listener reads tls_certificate and
%% tls_allowed_ciphers. Both names are accepted, and an explicit tls-*
%% wins.
icecast_ssl_names(Paths) ->
    %% The check, not the map's iteration order, decides that tls wins.
    lists:foldl(fun({Tls, Ssl}, Acc) ->
                        case {maps:is_key(Tls, Acc), maps:find(Ssl, Acc)} of
                            {false, {ok, V}} -> Acc#{Tls => V};
                            _ -> Acc
                        end
                end, Paths,
                [{tls_certificate, ssl_certificate}, {tls_allowed_ciphers, ssl_allowed_ciphers}]).

security(C) ->
    Change = [kv(E#xmlElement.content) || #xmlElement{name = 'changeowner', content = _} = E <- elements(C)],
    Base = kv([E || #xmlElement{name = N} = E <- elements(C), N =/= 'changeowner']),
    Sec = case Change of
              [Owner | _] -> Base#{changeowner => Owner};
              [] -> Base
          end,
    %% <chroot> is 0 unless set, as Icecast's default.
    Sec1 = Sec#{chroot => maps:get(chroot, Sec, "0")},
    inapplicable(Sec1),
    Sec1.

%% The station runs unprivileged in its own root, so the settings that
%% would drop privileges or change the root cannot apply. Each one that
%% is set says so once, at load, rather than being ignored in silence.
inapplicable(Sec) ->
    Chroot = maps:get(chroot, Sec, "0"),
    case Chroot =:= "0" orelse Chroot =:= "" of
        true -> ok;
        false -> warn("config: <chroot> does not apply: the station runs unprivileged in its own root", [])
    end,
    Owner = maps:get(changeowner, Sec, #{}),
    [begin
         case maps:find(K, Owner) of
             {ok, V} when V =/= "" ->
                 warn("config: <changeowner><~s> does not apply: the station runs unprivileged in its own root", [K]);
             _ -> ok
         end
     end || {K, _} <- [{user, user}, {group, group}]].

%% <header name= value= status=/>: attributes per the docs; <name>, <value>
%% and <status> children are accepted too.
headers(C) ->
    [#{name => hv(E, name, ""), value => hv(E, value, ""), status => hv(E, status, "*")}
     || #xmlElement{name = header} = E <- elements(C)].

hv(E, Key, Default) ->
    case attr(E#xmlElement.attributes, Key, undefined) of
        undefined -> case child_text(E, Key) of "" -> Default; V -> V end;
        V -> V
    end.

%% <alias source="/foo" dest="/bar"/> (attributes, per the docs). Child
%% elements of the same names are accepted too.
aliases(C) ->
    lists:foldl(fun(#xmlElement{name = alias, attributes = A, content = Content}, Acc) ->
                        Src = case attr(A, source, undefined) of
                            undefined -> maps:get(source, kv(Content), "");
                            S -> S
                        end,
                        Dst = case attr(A, dest, undefined) of
                            undefined -> maps:get(dest, kv(Content), "");
                            D -> D
                        end,
                        [{Src, Dst} | Acc];
                   (_, Acc) -> Acc
                end, [], elements(C)).

limits_defaults(S) ->
    Defaults = #{clients => 100, sources => 2, queue_size => 102400, client_timeout => 30,
                 header_timeout => 15, source_timeout => 10, burst_on_connect => 1,
                 burst_size => 65536},
    S#ice_config{limits = maps:merge(Defaults, S#ice_config.limits)}.

logging_defaults(S) ->
    Defaults = #{accesslog => "access.log", errorlog => "error.log", playlistlog => undefined,
                 loglevel => 4, logsize => 0, logarchive => 0},
    S#ice_config{logging = maps:merge(Defaults, S#ice_config.logging)}.

paths_defaults(S) ->
    Defaults = #{basedir => "./", logdir => "./logs", pidfile => "./icecast.pid",
                 webroot => "./web", adminroot => "./admin"},
    S#ice_config{paths = maps:merge(Defaults, S#ice_config.paths)}.

default(Key) ->
    element(record_index(Key), paths_defaults(logging_defaults(limits_defaults(#ice_config{})))).

%% Config loads before the logger starts, so warnings are collected and
%% returned to the caller to emit once the log is up.
warn(Fmt, Args) ->
    case erlang:get(ice_config_warnings) of
        undefined -> ice_log:warning(Fmt, Args);
        Ws -> erlang:put(ice_config_warnings, [io_lib:format(Fmt, Args) | Ws])
    end.

%% The table is public so any process can read. When created outside the
%% application (tests), a heir keeps it alive across the creator's exit.
store(Config) ->
    ensure_table(),
    ets:insert(?TABLE, {config, Config}).

ensure_table() ->
    case ets:info(?TABLE) of
        undefined ->
            Owner = case whereis(ice_sup) of
                undefined -> self();
                Pid -> Pid
            end,
            Heir = case Owner =:= self() of
                true -> [{heir, spawn(fun heir_loop/0), none}];
                false -> [{heir, Owner, none}]
            end,
            ets:new(?TABLE, [named_table, public, {read_concurrency, true} | Heir]),
            ok;
        _ ->
            ok
    end.

%% A table with no owner dies with its creator; tests create configs from
%% short-lived processes, so park ownership on a tiny long-lived process.
heir_loop() ->
    receive stop -> ok end.

record_index(path) -> 2;
record_index(hostname) -> 3;
record_index(location) -> 4;
record_index(admin) -> 5;
record_index(fileserve) -> 6;
record_index(server_id) -> 7;
record_index(limits) -> 8;
record_index(auth) -> 9;
record_index(directories) -> 10;
record_index(listen_sockets) -> 11;
record_index(http_headers) -> 12;
record_index(mounts) -> 13;
record_index(paths) -> 14;
record_index(logging) -> 15;
record_index(security) -> 16;
record_index(master) -> 17;
record_index(relays) -> 18;
record_index(aliases) -> 19;
record_index(mp3_metadata_interval) -> 20;
record_index(threadpool_size) -> 21;
record_index(Key) -> error({unknown_config_key, Key}).

%% ------------------------------------------------------------------
%% XML helpers
%% ------------------------------------------------------------------

%% Text of a named child element, for values given as children.
child_text(E, Name) ->
    case [C || #xmlElement{name = N} = C <- elements(E#xmlElement.content), N =:= Name] of
        [#xmlElement{content = Content} | _] -> text(Content);
        [] -> ""
    end.

%% Attribute lookup on xmerl's #xmlAttribute{} records.
attr(Attrs, Name, Default) ->
    case [V || #xmlAttribute{name = N, value = V} <- Attrs, N =:= Name] of
        [V | _] -> V;
        [] -> Default
    end.

%% Child elements only, dropping whitespace text nodes.
elements(#xmlElement{content = C}) ->
    [E || #xmlElement{} = E <- C];
elements(C) when is_list(C) ->
    [E || #xmlElement{} = E <- C].

text([#xmlText{value = V} | _]) -> V;
text([#xmlElement{} | _]) -> "";
text(_) -> "".

%% Tag -> value pairs for a block's children. Hyphens become underscores.
kv(C) ->
    maps:from_list([{tag_to_atom(N), text(Content)}
                    || #xmlElement{name = N, content = Content} <- elements(C)]).

%% Numeric-looking values become integers; everything else stays a string.
integers(M) ->
    maps:map(fun(_K, V) when is_list(V) ->
                case string:to_integer(V) of
                    {I, ""} -> I;
                    _ -> V
                end;
               (_, V) -> V
            end, M).

to_int(S) when is_list(S) ->
    case string:to_integer(S) of
        {I, ""} -> I;
        _ -> error({invalid_integer, S})
    end;
to_int(I) when is_integer(I) -> I.

%% An integer when the text is numeric, else the text unchanged.
to_int(S, Default) when is_list(S) ->
    case string:to_integer(S) of
        {I, ""} -> I;
        _ -> Default
    end.

tag_to_atom(Name) ->
    list_to_atom(lists:flatten(string:replace(atom_to_list(Name), "-", "_", all))).
