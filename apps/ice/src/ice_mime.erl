%%%-------------------------------------------------------------------
%% @doc Content types for the files the station serves from webroot,
%% from a mime.types file, as Icecast's fserve.c reads one. A line is a
%% type followed by the extensions that map to it; a # starts a comment.
%% The file's location is <paths><mime-types>; when there is no file, or
%% an extension is not in it, the caller falls back to its own map.
%% @end
%%%-------------------------------------------------------------------
-module(ice_mime).

-export([type/2]).

%% The content type for Path's extension, from the file at File:
%% undefined when the file cannot be read, the path has no extension,
%% or the extension is not listed, and the caller falls back.
-spec type(file:filename(), binary() | string()) -> binary() | undefined.
type(File, Path) ->
    %% the file lists extensions without their dot
    case unicode:characters_to_binary(
           string:lowercase(filename:extension(to_list(Path)))) of
        <<$., Ext/binary>> ->
            case lookup(Ext, load(File)) of
                undefined -> undefined;
                Type -> unicode:characters_to_binary(Type)
            end;
        %% no extension: nothing to look up
        <<>> -> undefined
    end.

to_list(P) when is_binary(P) -> unicode:characters_to_list(P);
to_list(P) -> P.

%% The file is small and read once per call: a static file is served
%% rarely, and this keeps no state to go stale on a config reload.
load(File) ->
    case file:read_file(File) of
        {ok, Body} -> parse(Body);
        {error, _} -> []
    end.

parse(Body) ->
    [{string:lowercase(Ext), Type}
     || Line <- binary:split(Body, <<"\n">>, [global]),
        [Type | Exts] <- [tokens(Line)],
        length(Exts) > 0,
        Ext <- Exts].

tokens(Line) ->
    %% binaries throughout: string:split on a binary keeps a binary
    case binary:split(Line, <<"#">>) of
        [Before, _] -> split_ws(Before);
        [Whole] -> split_ws(Whole)
    end.

split_ws(Bin) ->
    %% any whitespace: real mime.types files use tabs, and CRLF leaves a
    %% \r on the last extension of a line
    [T || T <- re:split(Bin, <<"\\s+">>, [{return, binary}, trim]), T =/= <<>>].

lookup(_Ext, []) -> undefined;
lookup(Ext, [{Ext, Type} | _]) -> Type;
lookup(Ext, [_ | Rest]) -> lookup(Ext, Rest).
