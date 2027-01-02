%%%-------------------------------------------------------------------
%% @doc Watches the music directory: lists audio files and zip members
%% recursively, sorted, and hands the catalog to the queue every
%% scan_ms. A missing directory is an empty catalog, not a crash.
%% @end
%%%-------------------------------------------------------------------
-module(playout_scanner).

-behaviour(gen_server).

-include_lib("kernel/include/file.hrl").

-export([start_link/0, scan/1, catalog/0, subscribe/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(SERVER, ?MODULE).

-type track() :: #{ref := string(), title := string(), kind := file | zip_member,
                   artist => string() | undefined, album_tag => string() | undefined,
                   genre => string() | undefined, track_no => pos_integer() | undefined}.

%% Receive {catalog, [track()]} on every scan that changes the catalog.
%% The library index (another app) is built from these, by message, so
%% playout stays independent of it.
-spec subscribe(pid()) -> ok.
subscribe(Pid) ->
    gen_server:cast(?SERVER, {subscribe, Pid}).

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?SERVER}, ?MODULE, [], []).

%% The catalog of a directory: every audio file and every audio member
%% of every zip, recursively, sorted by title. Never raises.
-spec scan(file:filename()) -> [track()].
scan(Dir) ->
    {Tracks, _} = scan_roots([Dir], #{}),
    Tracks.

scan_roots(Roots, Cache) ->
    {Tracks, Next} = lists:foldl(fun(Root, Acc) -> tracks(Root, Cache, Acc) end,
                                 {[], #{}}, Roots),
    {lists:sort(fun(A, B) -> maps:get(title, A) =< maps:get(title, B) end, Tracks), Next}.

%% The last catalog the scanner handed to the queue.
-spec catalog() -> [track()].
catalog() ->
    gen_server:call(?SERVER, catalog).

init([]) ->
    {ok, #{catalog => [], roots => roots_from_env(), subs => [],
           dir => undefined, cache => undefined, next_scan => now_ms()}, 0}.

roots_from_env() ->
    case playout_env:get(dir) of
        D when D =:= undefined; D =:= "" -> [];
        D -> [D]
    end.

%% Every handler returns the time left until the next scan, which the
%% state holds as a deadline. A gen_server callback that answers without
%% a timeout cancels the one pending, so the rescan would stop for good
%% at the first subscribe or catalog call; and one that answers with the
%% full interval postpones the scan on every such message, so a caller
%% polling the catalog would starve it. The remaining time does neither.
handle_call(catalog, _From, S) -> {reply, maps:get(catalog, S), S, until_scan(S)};
handle_call(_Request, _From, S) -> {reply, ok, S, until_scan(S)}.

%% A new subscriber is told the catalog as it is now: a scan that finds
%% no change publishes nothing, so a subscriber that only listened for
%% the next one could wait forever for a library that is already there.
handle_cast({subscribe, Pid}, S) ->
    case maps:get(catalog, S) of
        [] -> ok;
        Catalog -> Pid ! {catalog, Catalog}
    end,
    {noreply, S#{subs => lists:usort([Pid | maps:get(subs, S)])}, until_scan(S)};
handle_cast(_Msg, S) -> {noreply, S, until_scan(S)}.

%% Only the scanner publishes. A linked, single-use worker does slow
%% filesystem and probe work while catalog reads keep returning promptly.
handle_info(timeout, #{worker := _} = S) -> {noreply, S};
handle_info(timeout, #{roots := Roots, dir := Dir, cache := Cached} = S) ->
    Parent = self(),
    Worker = spawn_link(fun() ->
        Old = case Cached of
                  undefined -> playout_tag_cache:load(Dir);
                  _ -> Cached
              end,
        {Tracks, Next} = scan_roots(Roots, Old),
        Parent ! {scanned, self(), Roots, Dir, Tracks, Next, Next =/= Old}
    end),
    {noreply, S#{worker => Worker}};
handle_info({scanned, Pid, Roots, Dir, Cat, Cache, Changed},
            #{worker := Pid, roots := Roots, dir := Dir} = S) ->
    case Changed of
        true -> playout_tag_cache:save(Dir, Cache);
        false -> ok
    end,
    [case filelib:is_dir(R) of
         false -> warn_once({missing_dir, R}, "playout: directory ~ts does not exist; waiting", [R]);
         true -> clear_warning({missing_dir, R})
     end || R <- Roots],
    case Cat =:= maps:get(catalog, S) of
        true -> ok;
        false ->
            %% The single instance's queue, when there is one: in playlist
            %% mode no queue is registered and the instances take the
            %% catalog from the message below.
            case whereis(playout_queue) of
                undefined -> ok;
                _ -> playout_queue:set_catalog(Cat), playout_queue:play()
            end,
            [P ! {catalog, Cat} || P <- maps:get(subs, S)]
    end,
    Ready = maps:remove(worker, S),
    {noreply, Ready#{catalog => Cat, cache => Cache, next_scan => now_ms() + scan_ms()}, scan_ms()};
handle_info({library_roots, Roots, Dir}, S) when is_list(Roots) ->
    Effective = case Roots of [] -> roots_from_env(); _ -> Roots end,
    change_roots(Effective, Dir, S);
handle_info({library_roots, Roots}, S) when is_list(Roots) ->
    change_roots(Roots, maps:get(dir, S), S);
%% A subscription by plain message, from a process in another app that
%% must not call into this one. Answered like the cast.
handle_info({subscribe, Pid}, S) when is_pid(Pid) ->
    handle_cast({subscribe, Pid}, S);
handle_info(_Info, S) -> {noreply, S, until_scan(S)}.

change_roots(Roots, Dir, #{roots := Roots, dir := Dir, worker := _} = S) ->
    {noreply, S};
change_roots(Roots, Dir, #{worker := Pid} = S) ->
    %% Stop probing a removed folder immediately. A late result from this
    %% worker cannot match the new worker's pid.
    stop_scan(Pid),
    change_roots(Roots, Dir, maps:remove(worker, S));
change_roots(Roots, Dir, S) ->
    Cache = case maps:get(dir, S) of Dir -> maps:get(cache, S); _ -> undefined end,
    Next = S#{roots => Roots, dir => Dir, cache => Cache, next_scan => now_ms()},
    {noreply, Next, until_scan(Next)}.

%% How often the roots are rescanned, and how long until the next one.
scan_ms() -> playout_env:get(scan_ms, 5000).

until_scan(#{worker := _}) -> infinity;
until_scan(S) -> max(0, maps:get(next_scan, S) - now_ms()).

now_ms() -> erlang:monotonic_time(millisecond).

stop_scan(Pid) -> unlink(Pid), exit(Pid, shutdown), ok.

terminate(_Reason, #{worker := Pid}) -> stop_scan(Pid);
terminate(_Reason, _S) -> ok.

code_change(_OldVsn, S, _Extra) -> {ok, S}.

%% ------------------------------------------------------------------

tracks(Dir, Cache, Acc) ->
    case file:list_dir(Dir) of
        {ok, Names} ->
            lists:foldl(fun(Name, A) -> entry(filename:join(Dir, Name), Name, Cache, A) end, Acc, Names);
        {error, _} ->
            Acc
    end.

entry(Path, Name, Cache, {Found, Next} = Acc) ->
    case file:read_file_info(Path, [{time, posix}]) of
        {ok, #file_info{type = directory}} ->
            tracks(Path, Cache, Acc);
        {ok, Info = #file_info{type = regular}} ->
            case filename:extension(string:lowercase(Name)) of
                ".zip" -> {zip_members(Path) ++ Found, Next};
                Ext ->
                    case playout_audio:is_audio(Name) of
                        true ->
                            Abs = filename:absname(Path),
                            {Tags, Updated} = playout_tag_cache:lookup(Abs, Info, Cache, Next),
                            %% The title tag when the file has one, else the stem.
                            Title = case maps:get(title, Tags, undefined) of
                                        undefined -> filename:basename(Name, Ext);
                                        T -> T
                                    end,
                            %% album and name are what the play order sorts
                            %% on: the directory keeps an album whole and in
                            %% track order, the name is the file's own. The
                            %% tag fields are what the library index selects on.
                            {[#{ref => Abs, title => Title, kind => file,
                               album => filename:dirname(Abs), name => Name,
                               artist => maps:get(artist, Tags, undefined),
                               album_tag => maps:get(album, Tags, undefined),
                               genre => maps:get(genre, Tags, undefined),
                               track_no => maps:get(track_no, Tags, undefined)} | Found], Updated};
                        false -> Acc
                    end
            end;
        _ ->
            Acc
    end.

zip_members(Path) ->
    Zip = filename:absname(Path),
    [#{ref => playout_zip:ref(Zip, Member),
       title => filename:basename(Member, filename:extension(Member)),
       kind => zip_member, album => Zip, name => Member}
     || {Member, _} <- playout_zip:members(Zip)].


warn_once(Key, Fmt, Args) ->
    case erlang:get(Key) of
        true -> ok;
        _ -> erlang:put(Key, true), logger:warning(Fmt, Args)
    end.

clear_warning(Key) -> erlang:erase(Key), ok.
