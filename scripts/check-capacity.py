#!/usr/bin/env python3
"""Exercise already assembled core and prod releases on loopback with generated audio."""
import argparse
import concurrent.futures
import contextlib
import http.client
import json
import os
from pathlib import Path
import platform
import secrets
import shutil
import socket
import subprocess
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
HOST = "127.0.0.1"


def metrics(pid):
    """Linux process-level counters. Report unavailable on other hosts."""
    root = Path("/proc") / str(pid)
    if not (root / "stat").exists():
        return None, None
    fields = (root / "stat").read_text().split()
    if "beam" not in fields[1]:
        return None, None
    seconds = (int(fields[13]) + int(fields[14])) / os.sysconf("SC_CLK_TCK")
    peak = next(line for line in (root / "status").read_text().splitlines() if line.startswith("VmHWM:"))
    return seconds, int(peak.split()[1])


@contextlib.contextmanager
def running(args, env=None, cwd=None):
    with subprocess.Popen(args, env=env, cwd=cwd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL) as child:
        try:
            yield child
        finally:
            child.terminate()
            try:
                child.wait(timeout=8)
            except subprocess.TimeoutExpired:
                child.kill()


def wait_for(port, mount, child):
    for _ in range(100):
        if child.poll() is not None:
            raise RuntimeError("Test process exited during startup")
        connection = http.client.HTTPConnection(HOST, port, timeout=2)
        try:
            connection.request("GET", mount)
            if connection.getresponse().status == 200:
                return
        except ConnectionRefusedError:
            pass
        finally:
            connection.close()
        time.sleep(.1)
    raise RuntimeError("Test mount did not open")


def workload(port, count, duration, capture):
    start = threading.Barrier(count, timeout=15)

    def listen(index):
        stream = http.client.HTTPConnection(HOST, port, timeout=6)
        try:
            start.wait()
            then = time.monotonic()
            stream.request("GET", "/tone")
            response = stream.getresponse()
            if response.status != 200 or response.getheader("Content-Type") != "audio/mpeg":
                raise RuntimeError(f"listener {index} received HTTP {response.status}")
            first = response.read(1024)
            if len(first) != 1024:
                raise RuntimeError("Early EOF")
            last = time.monotonic()
            latency = last - then
            until = last + duration
            gap = 0
            received = len(first)
            if index == 0:
                capture.write(first)
            while last < until:
                block = response.read(4096)
                if not block:
                    raise RuntimeError(f"listener {index} disconnected")
                if index == 0:
                    capture.write(block)
                received += len(block)
                now = time.monotonic()
                gap, last = max(gap, now - last), now
            if received < 14000 * duration or latency > 3 or gap > 3:
                raise RuntimeError(f"listener {index}: bytes={received}, first={latency}, gap={gap}")
            return latency, received, gap
        finally:
            stream.close()

    with concurrent.futures.ThreadPoolExecutor(count) as pool:
        return list(pool.map(listen, range(count)))


def verify_formats(port, password, work):
    """Check early join and decode separately from the sustained MP3 workload."""
    for codec, mux, mime in (("aac", "adts", "audio/aac"), ("libopus", "ogg", "audio/ogg")):
        mount = "/" + mux
        target = f"icecast://source:{password}@{HOST}:{port}{mount}"
        with running(["ffmpeg", "-nostdin", "-loglevel", "error", "-re", "-f", "lavfi",
                      "-i", "sine=frequency=660", "-c:a", codec, "-b:a", "96k", "-f", mux,
                      "-content_type", mime, target]) as source:
            wait_for(port, mount, source)
            with contextlib.closing(http.client.HTTPConnection(HOST, port, timeout=8)) as conn:
                conn.request("GET", mount)
                response = conn.getresponse()
                if response.status != 200 or response.getheader("Content-Type") != mime:
                    raise RuntimeError(f"Incorrect response for {mime}")
                # A byte limit can split a compressed frame. Decode a bounded
                # prefix while the last complete frame is still available.
                capture = work / (mux + ".wav")
                subprocess.run(["ffmpeg", "-loglevel", "error", "-xerror", "-i", "pipe:0",
                                "-t", "1", str(capture)], input=response.read(48000), check=True, timeout=10)
            subprocess.run(["python3", str(ROOT / "scripts/check-tone.py"), str(capture), "660"],
                           check=True, stdout=subprocess.DEVNULL)


def verify(profile, count, seconds, work, formats):
    release = work / "station"
    shutil.copytree(ROOT / "_build" / profile / "rel/station", release)
    with socket.socket() as sock:
        sock.bind((HOST, 0))
        port = sock.getsockname()[1]
    password = secrets.token_hex(12)
    config = work / "icecast.xml"
    config.write_text(f"""<icecast><hostname>radio.example.com</hostname>
<limits><clients>{count + 16}</clients><sources>2</sources></limits>
<authentication><source-password>{password}</source-password><admin-user>admin</admin-user>
<admin-password>{password}</admin-password></authentication>
<listen-socket><port>{port}</port><bind-address>{HOST}</bind-address></listen-socket>
<paths><logdir>{work}</logdir><webroot>{work}</webroot><adminroot>{work}</adminroot></paths>
<logging><accesslog>access.log</accesslog><errorlog>error.log</errorlog></logging></icecast>""")
    env = {k: v for k, v in os.environ.items() if not k.startswith(("STATION_", "PLAYOUT_", "ICE_"))}
    env.update(ICE_CONFIG=str(config), HOME=str(work))
    vm_args, = release.glob("releases/*/vm.args")
    vm_args.write_text(f"-sname bench{os.getpid()}@localhost\n-kernel inet_dist_use_interface {{127,0,0,1}}\n"
                       + "".join(line for line in vm_args.read_text().splitlines(True)
                                 if not line.startswith("-sname ")))
    with running(["./bin/station", "foreground"], env, release) as server:
        wait_for(port, "/status-json.xsl", server)
        if formats:
            verify_formats(port, password, work)
        url = f"http://{HOST}:{port}/tone"
        ffmpeg = ["ffmpeg", "-nostdin", "-loglevel", "error"]
        with running(ffmpeg + ["-re", "-f", "lavfi", "-i", "sine=frequency=440",
                                "-c:a", "libmp3lame", "-b:a", "128k", "-f", "mp3",
                                "-content_type", "audio/mpeg", f"icecast://source:{password}@{HOST}:{port}/tone"]) as source:
            wait_for(port, "/tone", source)
            probe = subprocess.run(["curl", "-fs", "--max-time", "2", "-H", "Icy-MetaData: 1",
                                    "-D", "-", "-o", str(work / "icy.bin"), url],
                                   stdout=subprocess.PIPE, timeout=5, text=True)
            if (probe.returncode != 28 or "icy-metaint:" not in probe.stdout.lower()
                    or (work / "icy.bin").stat().st_size < 16000):
                raise RuntimeError("Expected continuous ICY data until curl's timeout")
            before, _ = metrics(server.pid)
            start = time.monotonic()
            capture = work / "sample.mp3"
            with capture.open("wb") as output:
                results = workload(port, count, seconds, output)
            elapsed = time.monotonic() - start
            after, peak = metrics(server.pid)
            subprocess.run(["python3", str(ROOT / "scripts/check-tone.py"), str(capture), "440"], check=True,
                           stdout=subprocess.DEVNULL)
            progress = subprocess.check_output(ffmpeg + ["-xerror", "-i", str(capture), "-progress", "pipe:1",
                                                         "-f", "null", "-"], text=True)
            decoded = max(int(row.split("=")[1]) for row in progress.splitlines()
                          if row.startswith("out_time_us=")) / 1_000_000
            if decoded < seconds - 1:
                raise RuntimeError(f"Only {decoded}s decoded during {seconds}s of reception")
            print(json.dumps(dict(profile=profile, platform=platform.platform(), cpus=os.cpu_count(),
                                  early_join=["AAC/ADTS", "Opus/Ogg"] if formats else [],
                                  listeners=count, seconds=seconds, bitrate_kbps=128, disconnects=0,
                                  decoded_seconds=round(decoded, 2),
                                  cpu_percent=round(100*(after-before)/elapsed, 1) if after is not None else None,
                                  peak_rss_kib=peak, slowest_first_kib_ms=round(max(r[0] for r in results)*1000),
                                  max_read_gap_ms=round(max(r[2] for r in results)*1000),
                                  min_bytes=min(r[1] for r in results))), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--listeners", type=int, default=24)
    parser.add_argument("--seconds", type=int, default=60)
    parser.add_argument("--formats", action="store_true", help="Also check AAC and Ogg Opus early joins")
    args = parser.parse_args()
    if not 1 <= args.listeners <= 500 or args.seconds < 5:
        parser.error("Choose 1–500 listeners and at least 5 seconds")
    for profile in ("core", "prod"):
        with tempfile.TemporaryDirectory(prefix="station-capacity-") as directory:
            verify(profile, args.listeners, args.seconds, Path(directory), args.formats)
