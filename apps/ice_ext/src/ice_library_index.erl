%%%-------------------------------------------------------------------
%% @doc The library index, kept from the scanner's catalog.
%%
%% playout's scanner publishes {catalog, Tracks} to its subscribers; this
%% process is one, and turns each catalog into the index the store
%% resolves playlists against. That is the boundary between the two apps:
%% playout's track maps become the store's track records here, and
%% neither app calls the other. The catalog is a whole library, so each
%% one replaces the index: a file removed from the library goes.
%%
%% The scanner may not be running yet when this starts, or may restart;
%% the subscription is asked for again, by message, until it takes. The
%% scanner answers it with the catalog as it is, since a scan that finds
%% no change publishes nothing.
%% @end
%%%-------------------------------------------------------------------
-module(ice_library_index).

-behaviour(gen_server).

-export([start_link/0, from_scan/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3]).

-define(SERVER, ?MODULE).
-define(SCANNER, playout_scanner).
-define(RETRY_MS, 500).

-include("ice_playlists.hrl").

-spec start_link() -> {ok, pid()} | {error, term()}.
start_link() ->
    gen_server:start_link({local, ?SERVER}, ?MODULE, [], []).

%% The scanner's track maps as index records. The album is the tag, not
%% the directory: the index selects and orders on what the file says.
-spec from_scan([map()]) -> [#track{}].
from_scan(Catalog) ->
    [#track{ref = maps:get(ref, T),
            title = maps:get(title, T, undefined),
            artist = maps:get(artist, T, undefined),
            album = maps:get(album_tag, T, undefined),
            genre = maps:get(genre, T, undefined),
            track_no = maps:get(track_no, T, undefined),
            kind = maps:get(kind, T, file)}
     || T <- Catalog, is_map(T), is_map_key(ref, T)].

init([]) ->
    process_flag(trap_exit, true),
    erlang:send_after(0, self(), subscribe),
    {ok, #{}}.

handle_call(_Request, _From, S) -> {reply, ok, S}.
handle_cast(_Msg, S) -> {noreply, S}.

handle_info({catalog, Catalog}, S) when is_list(Catalog) ->
    ok = ice_playlists_store:set_tracks(from_scan(Catalog)),
    {noreply, S};
handle_info(roots_changed, S) ->
    case whereis(?SCANNER) of
        undefined -> ok;
        Scanner -> send_roots(Scanner)
    end,
    {noreply, S};
handle_info(subscribe, S) ->
    case whereis(?SCANNER) of
        undefined ->
            erlang:send_after(?RETRY_MS, self(), subscribe),
            {noreply, S};
        Pid ->
            erlang:monitor(process, Pid),
            send_roots(Pid),
            Pid ! {subscribe, self()},
            {noreply, S}
    end;
%% The scanner went away: subscribe again when it is back, so a restart
%% of either side restores the index.
handle_info({'DOWN', _Ref, process, _Pid, _}, S) ->
    erlang:send_after(?RETRY_MS, self(), subscribe),
    {noreply, S};
handle_info(_Info, S) -> {noreply, S}.

send_roots(Scanner) ->
    {ok, Roots} = ice_playlists_store:roots(),
    Scanner ! {library_roots, Roots, ice_library:dir()}.

terminate(_Reason, _S) -> ok.

code_change(_OldVsn, S, _Extra) -> {ok, S}.
