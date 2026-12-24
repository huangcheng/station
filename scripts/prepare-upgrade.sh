#!/usr/bin/env bash
# Build an adjacent, state-compatible patch. See deploy/UPGRADES.md.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# != 1 || ! $1 =~ ^([0-9]+\.[0-9]+)\.([1-9][0-9]{0,8})$ ]]; then
    echo "Usage: $0 <next-patch-version> (e.g. 0.1.1)" >&2
    exit 1
fi
to=$1
from="${BASH_REMATCH[1]}.$((BASH_REMATCH[2] - 1))"
out="$PWD/_build/releases"
base="$out/station-$from.tar.gz"
if [[ ! -f "$base" ]]; then
    echo "Missing the exact preceding release archive: $base" >&2
    exit 1
fi

stage=$(mktemp -d "$out/.patch.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/base"
tar -xzf "$base" -C "$stage/base" "releases/$from" "lib/ice-$from" "lib/ice_ext-$from" "lib/playout-$from"
# Only the files the release itself carries: icecast.xml is runtime config,
# bind-mounted at deploy, not part of the archive.
cmp apps/ice/config/vm.args "$stage/base/releases/$from/vm.args" || {
    echo "vm.args changed; use a fresh install." >&2
    exit 1
}

# Version only a private copy; neither the source nor an installation is a build tree.
cp -RL apps rebar.config rebar.lock "$stage/"
[[ ! -d include ]] || cp -R include "$stage/"
for app in ice ice_ext playout; do
    sed -i.bak "s/{vsn, \"[0-9.]*\"}/{vsn, \"$to\"}/" "$stage/apps/$app/src/$app.app.src"
    rm -f "$stage/apps/$app/src/$app.app.src.bak"
done
sed -i.bak "s/{station, \"[0-9.]*\"}/{station, \"$to\"}/" "$stage/rebar.config"
rm -f "$stage/rebar.config.bak"
cd "$stage"
rebar3 as prod release >/dev/null
cd _build/prod/rel/station

# Compare executable code, not build timestamps. Never force out a busy module.
archive="station-$to.tar.gz"
erl -noshell -eval '
    [Base, From, To, Archive] = init:get_plain_arguments(),
    Apps = [ice, ice_ext, playout],
    %% The app list exactly as the .rel states it, OTP versions included, so a
    %% bumped OTP app or a dropped dependency is caught. Only the station apps
    %% have their version masked: that one is expected to change. The generator
    %% binds AppVsn fresh; reusing a bound name would match, not shadow.
    Mask = fun Mask(RelApps) ->
               lists:sort([case lists:member(A, Apps) of true -> {A, station}; false -> {A, AppVsn} end
                           || {A, AppVsn} <- RelApps])
           end,
    Read = fun(Root, V) ->
        Rel = filename:join([Root, "releases", V, "station"]),
        {ok, [{release, {"station", V}, Erts, RelApps}]} = file:consult(Rel ++ ".rel"),
        %% The app list exactly as the .rel states it, OTP versions included, so
        %% a bumped OTP app or a dropped dependency is caught. Only the station
        %% apps have their version masked: that one is expected to change.
        RelAppList = Mask(RelApps),
        Mods = lists:append([
            begin
                Bin = filename:join([Root, "lib", atom_to_list(A) ++ "-" ++ V, "ebin"]),
                {ok, [{application, A, Props}]} = file:consult(filename:join(Bin, atom_to_list(A) ++ ".app")),
                V = proplists:get_value(vsn, Props),
                %% vsn is the only property allowed to differ between two versions.
                [{A, Bin, lists:sort(proplists:get_value(modules, Props)),
                  proplists:delete(modules, proplists:delete(vsn, Props))}]
            end || A <- Apps]),
        {Erts, RelAppList, Mods}
    end,
    {OldErts, OldRelApps, OldMods} = Read(Base, From),
    {Erts, NewRelApps, NewMods} = Read(".", To),
    Require = fun
        (true, _) -> ok;
        (false, Why) ->
            io:format(standard_error, "~s; use a fresh install.~n", [Why]),
            halt(1)
    end,
    Require(OldErts =:= Erts, "OTP version changed"),
    Require(OldRelApps =:= NewRelApps, "Application layout changed"),
    Digest = fun(Bin, M) ->
        {ok, {M, Hash}} = beam_lib:md5(filename:join(Bin, atom_to_list(M) ++ ".beam")),
        Hash
    end,
    %% Added and removed modules are a module-set change: load_module cannot
    %% retire old code, and the running *_app/*_sup would keep executing it.
    Changed = fun(A, OldBin, NewBin, OldMs, NewMs, OldProps, NewProps) ->
        Added = NewMs -- OldMs,
        Removed = OldMs -- NewMs,
        io:format("~s added: ~p removed: ~p~n", [A, Added, Removed]),
        Require(Added =:= [] andalso Removed =:= [], "Module set changed"),
        Changed0 = [M || M <- NewMs, Digest(OldBin, M) =/= Digest(NewBin, M)],
        io:format("~s changed modules: ~p~n", [A, Changed0]),
        Require(not lists:member(list_to_atom(atom_to_list(A) ++ "_app"), Changed0) andalso
                not lists:member(list_to_atom(atom_to_list(A) ++ "_sup"), Changed0),
                "Startup or supervision changed"),
        %% A load_module-only appup never restarts the app, so its env,
        %% dependencies and callbacks would stay as the running node has them.
        Require(OldProps =:= NewProps, "Application metadata changed"),
        Changed0
    end,
    Steps = lists:append([
        begin
            {A, OldBin, OldMs, OldProps} = lists:keyfind(A, 1, OldMods),
            {A, NewBin, NewMs, NewProps} = lists:keyfind(A, 1, NewMods),
            C = Changed(A, OldBin, NewBin, OldMs, NewMs, OldProps, NewProps),
            [{A, NewBin, C}]
        end || A <- Apps]),
    Appups = [{A, Bin, {To, [{From, [{load_module, M, soft_purge, soft_purge, []} || M <- C]}],
                              [{From, [{load_module, M, soft_purge, soft_purge, []} || M <- C]}]}}
              || {A, Bin, C} <- Steps],
    [ok = file:write_file(filename:join(Bin, atom_to_list(A) ++ ".appup"), io_lib:format("~p.~n", [Appup]))
     || {A, Bin, Appup} <- Appups],
    Rel = filename:join(["releases", To, "station"]),
    %% systools needs the old .app of every app on the path, not only the changed ones.
    Path = [filename:join([Base, "lib", atom_to_list(A) ++ "-" ++ From, "ebin"]) || A <- Apps]
           ++ filelib:wildcard("lib/*/ebin"),
    ok = systools:make_relup(Rel, [filename:join(Base, "releases/" ++ From ++ "/station")], [filename:join(Base, "releases/" ++ From ++ "/station")],
                            [{path, Path}, {outdir, filename:dirname(Rel)}, warnings_as_errors]),
    %% Only versioned files. relx promotes the launcher after installation.
    Files = ["bin/station-" ++ To, "releases/" ++ To, "lib/ice-" ++ To, "lib/ice_ext-" ++ To, "lib/playout-" ++ To],
    ok = erl_tar:create(Archive, Files, [compressed]),
    halt().' -extra "$stage/base" "$from" "$to" "$stage/$archive"

# Keep the exact archive required by the next patch, even with concurrent builds.
if ! ln "$stage/$archive" "$out/"; then
    echo "Cannot publish $archive. Existing versions are never replaced; see deploy/UPGRADES.md." >&2
    exit 1
fi
echo "Upgrade package: $out/$archive"
