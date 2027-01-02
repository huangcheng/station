#!/usr/bin/env python3
"""Run a locally installed agent as the systemd dynamic user.

Only a digest staged by the administrator or the previous working build
can be selected. No host commands, downloads or remote file paths.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import select
import signal
import subprocess
import sys
import time


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def resolve(root, build):
    if not re.fullmatch("[0-9a-f]{64}", build):
        raise ValueError("Invalid agent digest")
    base = root / "agent.py"
    path = base if digest(base) == build else root / (build + ".py")
    if path.is_symlink() or digest(path) != build:
        raise ValueError("Agent digest mismatch")
    return path


def save(path, data):
    tmp = path.with_suffix(".tmp")
    with tmp.open("w") as stream:
        json.dump(data, stream)
        stream.flush()
        os.fsync(stream.fileno())
    tmp.replace(path)


def run(root, directory, args):
    state = directory / "selection.json"
    selected = json.loads(state.read_text()) if state.exists() else {"current": digest(root / "agent.py")}
    trial = None
    while True:
        build = trial["target"] if trial else selected["current"]
        read, write = os.pipe()
        env = dict(os.environ, STATION_RUNNER_FD=str(write), STATION_AGENT_ROOT=str(root))
        child = None
        try:
            try:
                path = resolve(root, build)
                child = subprocess.Popen([sys.executable, path, *args], env=env, pass_fds=(write,))
            except (OSError, ValueError):
                if not trial:
                    raise
            finally:
                os.close(write)
            if trial:
                # Two accepted leases, including the local PUT, within the
                # existing 20-second lease. Leave time to restart the old build.
                deadline = time.monotonic() + 12
                for _ in range(2):
                    if (not child or not select.select([read], [], [], max(0, deadline-time.monotonic()))[0]
                            or os.read(read, 1) != b"+"):
                        break
                else:
                    selected = dict(current=build, previous=selected["current"], applied=trial["id"])
                    save(state, selected)
                    trial = None
                if trial:
                    selected["failed"] = trial["id"]
                    save(state, selected)
                    trial = None
                    print("Agent trial failed, restoring previous build", file=sys.stderr, flush=True)
                    continue

            # One small atomic pipe write per switch, only after a fresh lease.
            while True:
                message = os.read(read, 1024)
                if not message:
                    return child.wait()
                if message.strip(b"+"):
                    action = json.loads(message.lstrip(b"+"))
                    break
            staged = root / "staged"
            allowed = (staged.read_text().strip() if staged.is_file() else None, selected.get("previous"))
            if (action["target"] in allowed and action["target"] != build
                    and re.fullmatch("[0-9a-f]{32}", action["id"])):
                trial = action
        finally:
            os.close(read)
            if child and child.poll() is None:
                child.terminate()
                try:
                    child.wait(timeout=1)
                except subprocess.TimeoutExpired:
                    child.kill()
                    child.wait()


def stop(*_):
    raise SystemExit(0)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, stop)
    sys.exit(run(Path(__file__).resolve().parent, Path(os.environ["STATE_DIRECTORY"]), sys.argv[1:]))
