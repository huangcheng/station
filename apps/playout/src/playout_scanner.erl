%%%-------------------------------------------------------------------
%% @doc Watches the music directory: lists audio files and zip members
%% recursively, sorted, and hands the catalog to the queue every
%% scan_ms. A missing directory is an empty catalog, not a crash.
%% @end
%%%-------------------------------------------------------------------
-module(playout_scanner).

-behaviour(gen_server).

-include_lib("kernel/include/file.hrl").

-export([start_link/0, scan/1, catalog/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(SERVER, ?MODULE).

-type track() :: #{ref := string(), title := string(), kind := file | zip_member}.

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?SERVER}, ?MODULE, [], []).

%% The catalog of a directory: every audio file and every audio member
%% of every zip, recursively, sorted by title. Never raises.
-spec scan(file:filename()) -> [track()].
scan(Dir) ->
    lists:sort(fun(A, B) -> maps:get(title, A) =< maps:get(title, B) end, tracks(Dir, [])).

%% The last catalog the scanner handed to the queue.
-spec catalog() -> [track()].
catalog() ->
    gen_server:call(?SERVER, catalog).

init([]) ->
    {ok, #{catalog => []}, 0}.

handle_call(catalog, _From, S) -> {reply, maps:get(catalog, S), S};
handle_call(_Request, _From, S) -> {reply, ok, S}.

handle_cast(_Msg, S) -> {noreply, S}.

handle_info(timeout, S) ->
    Dir = playout_env:get(dir),
    Cat = scan(Dir),
    case Dir of
        D when D =/= undefined, D =/= "" ->
            case filelib:is_dir(D) of
                false -> warn_once(missing_dir, "playout: directory ~ts does not exist; waiting", [D]);
                true -> clear_warning(missing_dir)
            end;
        _ -> ok
    end,
    case Cat =:= maps:get(catalog, S) of
        true -> ok;
        false -> playout_queue:set_catalog(Cat), playout_queue:play()
    end,
    {noreply, S#{catalog => Cat}, playout_env:get(scan_ms, 5000)};
handle_info(_Info, S) -> {noreply, S, playout_env:get(scan_ms, 5000)}.

terminate(_Reason, _S) -> ok.

code_change(_OldVsn, S, _Extra) -> {ok, S}.

%% ------------------------------------------------------------------

tracks(Dir, Acc) ->
    case file:list_dir(Dir) of
        {ok, Names} ->
            lists:foldl(fun(Name, A) -> entry(filename:join(Dir, Name), Name, A) end, Acc, Names);
        {error, _} ->
            Acc
    end.

entry(Path, Name, Acc) ->
    case file:read_file_info(Path) of
        {ok, #file_info{type = directory}} ->
            tracks(Path, Acc);
        {ok, #file_info{type = regular}} ->
            case filename:extension(string:lowercase(Name)) of
                ".zip" -> zip_members(Path) ++ Acc;
                Ext ->
                    case playout_audio:is_audio(Name) of
                        true ->
                            Abs = filename:absname(Path),
                            %% The title tag when the file has one, else the stem.
                            Title = case playout_audio:title(Abs) of
                                        undefined -> filename:basename(Name, Ext);
                                        T -> T
                                    end,
                            %% album and name are what the play order sorts
                            %% on: the directory keeps an album whole and in
                            %% track order, the name is the file's own.
                            [#{ref => Abs, title => Title, kind => file,
                               album => filename:dirname(Abs), name => Name} | Acc];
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
