%%%-------------------------------------------------------------------
%% @doc Server statistics: cumulative counters, live gauges, and one stat
%% map per connected source. Reads are lock-free (public ETS); writes go
%% through a gen_server so increments never race. Renders the <icestats>
%% tree from the documentation's "Server Statistics" page.
%% @end
%%%-------------------------------------------------------------------
-module(ice_stats).

-behaviour(gen_server).

-compile({no_auto_import, [get/1, get/2]}).

-export([start_link/0, stop/0, code_change/3]).
-export([bump/1, bump/2, set/2, get/1, get/2]).
-export([source_up/2, source_up/3, source_down/1, source_set/3, source_ip/2]).
-export([hide/1, unhide/1, all_sources/0, hidden/1, mark_hidden/1]).
-export([icestats/1]).
-export([get_source/1, apply_source/3]).
-export([icestats/0, sources/0, listenurl/1, source_tags/1, global_tags/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-define(TABLE, ?MODULE).
-define(SERVER, ?MODULE).

%% ETS layout:
%%   {counter, Key, N}            cumulative or gauge, atom Key
%%   {source, Mount, Props}       Props :: #{binary() => binary() | integer()}
%%   {started, StartIso}          server start, ISO 8601

-type key() :: atom() | {atom(), binary()}.

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?SERVER}, ?MODULE, [], []).

-spec stop() -> ok.
stop() ->
    gen_server:stop(?SERVER).

%% ------------------------------------------------------------------
%% Counter and gauge API
%% ------------------------------------------------------------------

-spec bump(key()) -> ok.
bump(Key) ->
    bump(Key, 1).

-spec bump(key(), integer()) -> ok.
bump(Key, N) ->
    gen_server:call(?SERVER, {bump, Key, N}).

-spec set(key(), term()) -> ok.
set(Key, Value) ->
    gen_server:call(?SERVER, {set, Key, Value}).

-spec get(key()) -> term().
get(Key) ->
    case ets:lookup(?TABLE, Key) of
        [{counter, _, N}] -> N;
        [] -> 0
    end.

%% Props are keyed by their source names (ice-name, ice-bitrate, ...);
%% the rendered tag names (server_name, ice_bitrate, ...) are accepted too.
-spec get({source, binary()}, binary()) -> binary() | integer() | undefined.
get({source, Mount}, Prop) ->
    case ets:lookup(?TABLE, Mount) of
        [{source, _, Props}] ->
            case maps:get(Prop, Props, undefined) of
                undefined -> maps:get(tag_to_source(Prop), Props, undefined);
                V -> V
            end;
        [] -> undefined
    end.

tag_to_source(<<"server_name">>) -> <<"ice-name">>;
tag_to_source(<<"server_description">>) -> <<"ice-description">>;
tag_to_source(<<"server_url">>) -> <<"ice-url">>;
tag_to_source(<<"ice_bitrate">>) -> <<"ice-bitrate">>;
tag_to_source(<<"audio_info">>) -> <<"audio-info">>;
tag_to_source(Other) -> Other.

%% ------------------------------------------------------------------
%% Source lifecycle
%% ------------------------------------------------------------------

%% A source connected. Props are its ice-* headers (binary keys and values).
-spec source_up(binary(), #{binary() => binary()}) -> ok.
source_up(Mount, Props) ->
    source_up(Mount, Props, client).

%% Kind is client for a SOURCE/PUT/Shoutcast source, relay for a pull relay.
-spec source_up(binary(), #{binary() => binary()}, client | relay) -> ok.
source_up(Mount, Props, Kind) ->
    gen_server:call(?SERVER, {source_up, Mount, Props, Kind}).

-spec source_down(binary()) -> ok.
source_down(Mount) ->
    gen_server:call(?SERVER, {source_down, Mount}).

-spec source_set(binary(), binary(), binary() | integer()) -> ok.
source_set(Mount, Key, Value) ->
    gen_server:call(?SERVER, {source_set, Mount, Key, Value}).

-spec source_ip(binary(), binary()) -> ok.
source_ip(Mount, Ip) ->
    source_set(Mount, <<"source_ip">>, Ip).

-spec sources() -> [binary()].
%% Mounts on air, as the public sees them: a hidden mount is not here.
sources() ->
    [Mount || {source, Mount, _} <- ets:tab2list(?TABLE), not hidden(Mount)].

%% Every mount on air, hidden or not: the admin API's view, as
%% Icecast's /admin/listmounts lists a hidden mount.
all_sources() ->
    [Mount || {source, Mount, _} <- ets:tab2list(?TABLE)].

%% A hidden mount is absent from the status pages, the JSON stats and
%% the playlist files, and still streams to a listener who knows the URL.
hidden(Mount) -> ets:member(?TABLE, {hidden, Mount}).

%% <hidden> from the mount's settings, for a source attached here or
%% replicated from a peer.
mark_hidden(Mount) ->
    case ice_hooks:mount_settings(Mount, ice_config:mount(Mount)) of
        {ok, #{hidden := "1"}} -> hide(Mount);
        _ -> unhide(Mount)
    end.

-spec all_sources() -> [binary()].
-spec hidden(binary()) -> boolean().
-spec mark_hidden(binary()) -> ok.
-spec hide(binary()) -> ok.
hide(Mount) -> ets:insert(?TABLE, {hidden_marker, {hidden, Mount}}), ok.

-spec unhide(binary()) -> ok.
unhide(Mount) -> ets:delete(?TABLE, {hidden, Mount}), ok.

%% A mount's props as the home node published them (cluster). A direct
%% ETS read; undefined when the mount is not known here.
-spec get_source(binary()) -> #{binary() => binary()} | undefined.
get_source(Mount) ->
    case ets:lookup(?TABLE, Mount) of
        [{source, _, Props}] -> Props;
        [] -> undefined
    end.

%% Apply a mount's counters and props as absolute values: plain inserts,
%% no bumps, so order never matters. Used by anything that mirrors a
%% mount's stats from elsewhere (the core itself never does).
-spec apply_source(binary(), [{atom(), integer()}], #{binary() => binary()}) -> ok.
apply_source(Mount, Counters, Props) ->
    %% <hidden> is decided in the caller's process: it reads the mount's
    %% settings through the hooks, and a handler that called back into
    %% this server would deadlock it inside the callback.
    mark_hidden(Mount),
    gen_server:call(?SERVER, {apply_source, Mount, Counters, Props}).


%% ------------------------------------------------------------------
%% The stats tree
%% ------------------------------------------------------------------

%% URL a listener would open for Mount, from <hostname> and the first
%% listen socket's port and tls flag.
-spec listenurl(binary()) -> binary().
listenurl(Mount) ->
    L = case ice_config:get(listen_sockets) of
        [] -> #{port => 8000};
        [S | _] -> S
    end,
    Scheme = case maps:get(tls, L, "0") of
        "1" -> <<"https">>;
        1 -> <<"https">>;
        _ -> <<"http">>
    end,
    Port = maps:get(port, L, 8000),
    Host = unicode:characters_to_binary(ice_config:get(hostname)),
    Default = case Scheme of <<"http">> -> 80; <<"https">> -> 443 end,
    Suffix = case Port =:= Default of
        true -> <<>>;
        false -> <<":", (integer_to_binary(Port))/binary>>
    end,
    <<Scheme/binary, "://", Host/binary, Suffix/binary, Mount/binary>>.

%% One source as #{RenderedTag => binary() | integer()}, the same tags
%% icestats/0 renders. Used by the JSON status, which transforms the XML.
-spec source_tags(binary()) -> #{binary() => binary() | integer()}.
source_tags(Mount) ->
    case ets:lookup(?TABLE, Mount) of
        [{source, _, Props}] ->
            Map = maps:fold(fun(K, V, Acc) ->
                            case lists:member(K, [<<"content-type">>, <<"source_ip">>, <<"user_agent">>,
                                                  <<"ice-public">>, <<"ice-description">>, <<"ice-name">>,
                                                  <<"ice-url">>, <<"ice-bitrate">>, <<"audio-info">>]) of
                                true -> Acc;
                                false -> Acc#{atom_to_binary(tag_for(K), utf8) => text(V)}
                            end
                    end, #{}, Props),
            Map#{<<"server_name">> => text(maps:get(<<"ice-name">>, Props, <<>>)),
                 <<"server_description">> => text(maps:get(<<"ice-description">>, Props, <<>>)),
                 <<"server_type">> => text(maps:get(<<"content-type">>, Props, <<>>)),
                 <<"server_url">> => text(maps:get(<<"ice-url">>, Props, <<>>)),
                 <<"listenurl">> => listenurl(Mount),
                 <<"listeners">> => get({listeners, Mount}),
                 <<"listener_peak">> => get({listener_peak, Mount}),
                 <<"max_listeners">> => max_listeners(Mount),
                 <<"public">> => text(maps:get(<<"ice-public">>, Props, <<"-1">>)),
                 <<"slow_listeners">> => get({slow_listeners, Mount}),
                 <<"source_ip">> => text(maps:get(<<"source_ip">>, Props, <<>>)),
                 <<"stream_start_iso8601">> => text(get({stream_start, Mount})),
                 <<"total_bytes_read">> => get({bytes_read, Mount}),
                 <<"total_bytes_sent">> => get({bytes_sent, Mount}),
                 <<"user_agent">> => text(maps:get(<<"user_agent">>, Props, <<>>)),
                 <<"mount">> => Mount};
        [] ->
            #{<<"mount">> => Mount}
    end.

max_listeners(Mount) ->
    case ice_hooks:mount_settings(Mount, ice_config:mount(Mount)) of
        {ok, #{max_listeners := N}} -> to_int(N);
        _ -> <<"unlimited">>
    end.

%% Global counters as the icestats/0 tags.
-spec global_tags() -> #{binary() => binary() | integer()}.
global_tags() ->
    #{<<"admin">> => text(ice_config:get(admin)),
      <<"host">> => text(ice_config:get(hostname)),
      <<"location">> => text(ice_config:get(location)),
      <<"server_id">> => text(ice_config:get(server_id)),
      <<"server_start_iso8601">> => server_start()}.

-spec icestats() -> iodata().
-spec icestats(public | hidden) -> iodata().
%% The stats tree, for the admin API and the status page. Hidden makes it
%% include hidden mounts, which the admin API lists; the public page
%% asks for the default and does not see them.
icestats() -> icestats(public).

icestats(Hidden) ->
    Start = server_start(),
    Sources = lists:sort([{M, P} || {source, M, P} <- ets:tab2list(?TABLE),
                                     Hidden =:= hidden orelse not hidden(M)]),
    [
        "<icestats>\n",
        elem(admin, text(ice_config:get(admin))),
        elem(client_connections, get(client_connections)),
        elem(clients, get(clients)),
        elem(connections, get(connections)),
        elem(file_connections, get(file_connections)),
        elem(host, text(ice_config:get(hostname))),
        elem(listener_connections, get(listener_connections)),
        elem(listeners, get(listeners)),
        elem(location, text(ice_config:get(location))),
        elem(server_id, text(ice_config:get(server_id))),
        elem(server_start_iso8601, Start),
        elem(source_client_connections, get(source_client_connections)),
        elem(source_relay_connections, get(source_relay_connections)),
        elem(source_total_connections, get(source_total_connections)),
        elem(sources, length(Sources)),
        elem(stats, get(stats)),
        elem(stats_connections, get(stats_connections)),
        [source_xml(M, P) || {M, P} <- Sources],
        "</icestats>\n"
    ].

server_start() ->
    case ets:lookup(?TABLE, started) of
        [{meta, started, S}] -> S;
        [] -> <<"">>
    end.

%% Stats whose value comes from a gauge counter rather than the props map.
source_xml(Mount, Props) ->
    Listeners = get({listeners, Mount}),
    Peak = get({listener_peak, Mount}),
    Slow = get({slow_listeners, Mount}),
    Read = get({bytes_read, Mount}),
    Sent = get({bytes_sent, Mount}),
    Started = get({stream_start, Mount}),
    MaxListeners = case ice_hooks:mount_settings(Mount, ice_config:mount(Mount)) of
        {ok, #{max_listeners := N}} -> integer_to_binary(to_int(N));
        _ -> <<"unlimited">>
    end,
    [
        "  <source mount=\"", quote(Mount), "\">\n",
        source_elems(Props),
        elem(audio_info, text(maps:get(<<"audio-info">>, Props, maps:get(<<"audio_info">>, Props, <<>>)))),
        elem(ice_bitrate, text(maps:get(<<"ice-bitrate">>, Props, <<>>))),
        elem(listener_peak, Peak),
        elem(listeners, Listeners),
        elem(listenurl, listenurl(Mount)),
        elem(max_listeners, MaxListeners),
        elem(public, text(maps:get(<<"ice-public">>, Props, <<"-1">>))),
        elem(server_description, text(maps:get(<<"ice-description">>, Props, <<>>))),
        elem(server_name, text(maps:get(<<"ice-name">>, Props, <<>>))),
        elem(server_type, text(maps:get(<<"content-type">>, Props, <<>>))),
        elem(slow_listeners, Slow),
        elem(source_ip, text(maps:get(<<"source_ip">>, Props, <<>>))),
        elem(stream_start_iso8601, Started),
        elem(total_bytes_read, Read),
        elem(total_bytes_sent, Sent),
        elem(user_agent, text(maps:get(<<"user_agent">>, Props, <<>>))),
        "  </source>\n"
    ].

%% Every other source-provided stat, under its own tag (title, genre,
%% ice-bitrate, ice-url, subtype, ...). Keys that are rendered above are
%% skipped here so they appear once.
source_elems(Props) ->
    Skip = [<<"audio-info">>, <<"audio_info">>, <<"ice-bitrate">>, <<"ice-public">>,
            <<"ice-description">>, <<"ice-name">>, <<"content-type">>, <<"source_ip">>,
            <<"user_agent">>, <<"ice-url">>],
    maps:fold(fun(K, V, Acc) ->
                case lists:member(K, Skip) of
                    true -> Acc;
                    false -> [Acc, elem(tag_for(K), text(V))]
                end
            end, [], Props).

%% A source controls its header names, so a tag is only ever an atom that
%% already exists (every stat the docs name is one). Anything else is
%% x_unknown. Without this a hostile source could exhaust the atom table
%% or inject markup through the stats XML.
tag_for(K) ->
    try binary_to_existing_atom(string:lowercase(K), utf8)
    catch _:_ -> x_unknown end.

elem(_Tag, <<>>) -> [];
elem(Tag, Value) when is_integer(Value) ->
    ["    <", atom_to_list(Tag), ">", integer_to_list(Value), "</", atom_to_list(Tag), ">\n"];
elem(Tag, Value) when is_binary(Value) ->
    ["    <", atom_to_list(Tag), ">", escape(Value), "</", atom_to_list(Tag), ">\n"];
elem(Tag, Value) when is_list(Value) ->
    elem(Tag, unicode:characters_to_binary(Value)).

text(undefined) -> <<>>;
text(V) when is_binary(V) -> V;
text(V) when is_list(V) -> unicode:characters_to_binary(V);
text(V) when is_integer(V) -> integer_to_binary(V);
text(true) -> <<"1">>;
text(false) -> <<"0">>.

escape(Bin) ->
    << <<(case C of $& -> <<"&amp;">>; $< -> <<"&lt;">>; $> -> <<"&gt;">>; $" -> <<"&quot;">>;
              _ -> <<C>> end)/binary>> || <<C>> <= Bin >>.

quote(Bin) -> escape(Bin).

to_int(N) when is_integer(N) -> N;
to_int(S) -> case string:to_integer(S) of {I, _} -> I; _ -> 0 end.

%% ------------------------------------------------------------------

init([]) ->
    Owner = case whereis(ice_sup) of
        undefined -> self();
        Pid -> Pid
    end,
    case ets:info(?TABLE) of
        undefined ->
            ets:new(?TABLE, [named_table, public, set, {keypos, 2}, {read_concurrency, true},
                            {heir, Owner, none}]);
        _ ->
            ok
    end,
    ets:insert(?TABLE, {meta, started, iso8601(now_ms())}),
    {ok, #{}}.

handle_call({source_up, Mount, Props, Kind}, _From, State) ->
    ets:insert(?TABLE, source(Mount, maps:merge(Props, #{
        <<"server_type">> => maps:get(<<"content-type">>, Props, <<"application/ogg">>)
    }))),
    %% Per-source counters reset on every (re)connect.
    [ets:delete(?TABLE, {K, Mount}) || K <- [listeners, listener_peak, slow_listeners,
                                                     bytes_read, bytes_sent]],
    ets:insert(?TABLE, counter_value(stream_start, Mount, iso8601(now_ms()))),
    incr(source_total_connections),
    case Kind of
        relay -> incr(source_relay_connections);
        client -> incr(source_client_connections)
    end,
    {reply, ok, State};
handle_call({apply_source, Mount, Counters, Props}, _From, State) ->
    New = not ets:member(?TABLE, Mount),
    ets:insert(?TABLE, source(Mount, Props)),
    [ets:insert(?TABLE, counter_value(K, Mount, V)) || {K, V} <- Counters],
    %% A mount mirrored for the first time starts every per-mount counter
    %% at zero, as a local one does; later applies only touch what they name.
    case New of
        true -> [ets:insert(?TABLE, counter_value(K, Mount, 0))
                 || K <- [listeners, listener_peak, slow_listeners, bytes_read, bytes_sent]];
        false -> ok
    end,
    {reply, ok, State};
handle_call({source_down, Mount}, _From, State) ->
    ets:delete(?TABLE, Mount),
    %% the hidden marker goes with the mount, so a remount without
    %% <hidden> is visible
    ets:delete(?TABLE, {hidden, Mount}),
    [ets:delete(?TABLE, {K, Mount}) || K <- [listeners, listener_peak, slow_listeners,
                                                     bytes_read, bytes_sent, stream_start]],
    {reply, ok, State};
handle_call({source_set, Mount, Key, Value}, _From, State) ->
    case ets:lookup(?TABLE, Mount) of
        [{source, Mount, Props}] -> ets:insert(?TABLE, source(Mount, Props#{Key => to_bin(Value)}));
        [] -> ok
    end,
    {reply, ok, State};
handle_call({bump, Key, N}, _From, State) ->
    ets:update_counter(?TABLE, Key, {3, N}, {counter, Key, 0}),
    maybe_track_peak(Key, N),
    {reply, ok, State};
handle_call({set, Key, Value}, _From, State) ->
    ets:insert(?TABLE, {counter, Key, Value}),
    {reply, ok, State};
handle_call(_Request, _From, State) ->
    {reply, ok, State}.

handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

%% listener_peak follows listeners up, never down.
maybe_track_peak({listeners, Mount}, N) when N > 0 ->
    L = get({listeners, Mount}),
    P = get({listener_peak, Mount}),
    case L > P of
        true -> ets:insert(?TABLE, counter_value(listener_peak, Mount, L));
        false -> ok
    end;
maybe_track_peak(_, _) ->
    ok.

to_bin(V) when is_binary(V) -> V;
to_bin(V) when is_list(V) -> unicode:characters_to_binary(V);
to_bin(V) when is_integer(V) -> integer_to_binary(V).

counter_value(Key, Mount, V) -> {counter, {Key, Mount}, V}.

incr(Key) ->
    ets:update_counter(?TABLE, Key, {3, 1}, {counter, Key, 0}).
source(Mount, Props) -> {source, Mount, Props}.

now_ms() ->
    erlang:system_time(millisecond).

iso8601(Ms) ->
    {{Y, Mo, D}, {H, Mi, S}} = calendar:system_time_to_universal_time(Ms, millisecond),
    list_to_binary(io_lib:format("~4..0B-~2..0B-~2..0BT~2..0B:~2..0B:~2..0BZ", [Y, Mo, D, H, Mi, S])).

%%% Identity: no record state changed in this release.
-spec code_change(term(), term(), term()) -> {ok, term()}.
code_change(_OldVsn, State, _Extra) -> {ok, State}.
