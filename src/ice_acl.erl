%%%-------------------------------------------------------------------
%% @doc <paths><allow-ip> and <deny-ip>: files of one IP per line, read
%% on every check so edits apply to new connections at once. deny-ip
%% wins over allow-ip. The files are small; a read per connection is
%% what Icecast does too.
%% @end
%%%-------------------------------------------------------------------
-module(ice_acl).

-export([check/1]).

%% ok | {deny, allow_ip | deny_ip} for a peer address.
-spec check(inet:ip_address()) -> ok | {deny, allow_ip | deny_ip}.
check(Ip) ->
    Paths = ice_config:get(paths),
    case lists:member(Ip, read(maps:get(deny_ip, Paths, undefined))) of
        true -> {deny, deny_ip};
        false ->
            case maps:get(allow_ip, Paths, undefined) of
                undefined -> ok;
                File ->
                    case lists:member(Ip, read(File)) of
                        true -> ok;
                        false -> {deny, allow_ip}
                    end
            end
    end.

read(undefined) -> [];
read(File) ->
    case file:read_file(File) of
        {ok, Bin} ->
            [Ip || Line <- binary:split(Bin, <<"\n">>, [global, trim_all]),
                   {ok, Ip} <- [inet:parse_address(string:trim(binary_to_list(Line)))]];
        {error, Reason} ->
            ice_log:warning("acl: cannot read ~ts: ~p", [File, Reason]),
            []
    end.
