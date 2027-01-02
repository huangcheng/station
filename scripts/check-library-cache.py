"""Measure two fresh scanner VMs with generated FLACs and count actual FFprobe calls."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time


def run(count):
    code = """
    Count = list_to_integer(os:getenv("TEST_COUNT")),
    {ok, Pid} = playout_scanner:start_link(),
    ok = playout_scanner:subscribe(self()),
    Start = erlang:monotonic_time(millisecond),
    Pid ! {library_roots, [os:getenv("TEST_MEDIA")], os:getenv("TEST_CACHE")},
    receive
        {catalog, Tracks} when length(Tracks) =:= Count ->
            true = lists:all(fun(#{title := Title}) -> Title =:= "Test tone" end, Tracks),
            io:format("~B~n", [erlang:monotonic_time(millisecond) - Start])
    after 300000 -> error(scan_timeout)
    end,
    gen_server:stop(Pid),
    halt().
    """
    project = Path(__file__).resolve().parents[1]
    subprocess.run(["rebar3", "compile"], cwd=project, check=True)
    with tempfile.TemporaryDirectory(prefix="station-library-") as temp:
        root = Path(temp).resolve()
        media = root / "music"
        media.mkdir()
        template = root / "tone.flac"
        subprocess.run(["ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", "sine=duration=0.1",
                        "-metadata", "title=Test tone", "-c:a", "flac", template], check=True)
        for i in range(count):
            shutil.copyfile(template, media / f"{i}.flac")
        time.sleep(1.1)
        probe = root / "ffprobe"
        calls = root / "calls"
        probe.write_text('#!/bin/sh\necho probe >> "$TEST_CALLS"\nexec "$TEST_PROBE" "$@"\n')
        probe.chmod(0o700)
        env = dict(os.environ, TEST_CALLS=str(calls), TEST_PROBE=shutil.which("ffprobe"),
                   TEST_MEDIA=str(media), TEST_CACHE=str(root), TEST_COUNT=str(count),
                   PATH=str(root) + os.pathsep + os.environ["PATH"])
        for label, expected in (("cold", count), ("warm", 0)):
            calls.write_text("")
            elapsed = subprocess.check_output(["erl", "-noshell", "-pa", project / "_build/default/lib/playout/ebin",
                                               "-eval", code], cwd=root, env=env, text=True, timeout=320)
            probes = len(calls.read_text().splitlines())
            print(label, count, "tracks", int(elapsed), "ms", probes, "probes", flush=True)
            if probes != expected:
                raise RuntimeError(f"Expected {expected} probes in the {label} VM")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tracks", type=int, default=1150)
    args = parser.parse_args()
    if args.tracks <= 0:
        parser.error("Choose a positive track count")
    run(args.tracks)
