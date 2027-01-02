"""Measure inter-read gaps through link loss and abrupt exit on disposable loopback nodes."""
import json
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess
import sys
import time
from urllib.request import urlopen

work = Path(sys.argv[1]).resolve()
edge = "http://127.0.0.1:18002"
origin = work / "rel-a"


def sources():
    with urlopen(edge + "/status-json.xsl", timeout=4) as res:
        rows = json.load(res)["icestats"]["source"] or []
    return rows if isinstance(rows, list) else [rows]


def fault(action):
    # Match the disposable node's exact config before triggering either fault.
    command = ("true = os:getenv(\"ICE_CONFIG\") =:= " + json.dumps(str(work / "node-a.xml"))
               + ", true = lists:member(b@localhost, nodes()), "
               + "spawn(fun() -> timer:sleep(800), " + action + " end), armed.")
    result = subprocess.check_output(["./bin/station", "eval", command], cwd=origin, timeout=10)
    if result.strip() != b"armed":
        raise RuntimeError("Could not arm the isolated test fault")


for test, action in [("disconnect", "erlang:disconnect_node(b@localhost)"), ("exit", "erlang:halt(1)")]:
    with ThreadPoolExecutor(1) as controller, urlopen(edge + "/playout", timeout=10) as response:
        data = bytearray()
        previous = time.monotonic()
        largest = 0
        pending = None
        start = previous
        while previous - start < 8:
            chunk = response.read(2048)
            if not chunk:
                raise RuntimeError("Existing listener disconnected")
            data.extend(chunk)
            now = time.monotonic()
            largest = max(largest, now - previous)
            previous = now
            if pending is None and now - start >= 1:
                pending = controller.submit(fault, action)
        if pending is None:
            raise RuntimeError("No audio received in time to arm the test fault")
        pending.result()
        rows = sources()
        if not any(r["mount"] == "/fb" and int(r["listeners"]) == 1 for r in rows):
            raise RuntimeError("Fallback listener count did not converge")
        print(test, "max 2 KiB read interval (ms)", round(largest * 1000), flush=True)
        capture = work / (test + ".mp3")
        capture.write_bytes(data)
        subprocess.run([sys.executable, str(Path(__file__).with_name("check-tone.py")), str(capture),
                        "440", "880"], check=True)
    for _ in range(70):
        rows = sources()
        expected = 1 if test == "disconnect" else 0
        if (sum(row["mount"] == "/playout" for row in rows) == expected
                and any(r["mount"] == "/fb" and int(r["listeners"]) == 0 for r in rows)):
            break
        time.sleep(.3)
    else:
        raise RuntimeError("Remote registration or fallback listener count did not converge")
