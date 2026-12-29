"""Short loopback-only listener capacity check for the generated playout fixture."""
import concurrent.futures
import http.client
import json
import sys
import threading
import time

port = int(sys.argv[1])
count = 12
start = threading.Barrier(count, timeout=8)


def listen(_):
    client = http.client.HTTPConnection("127.0.0.1", port, timeout=8)
    try:
        start.wait()
        began = time.monotonic()
        client.request("GET", "/playout")
        response = client.getresponse()
        if response.status != 200:
            raise RuntimeError(f"listener returned HTTP {response.status}")
        received = len(response.read(1024))
        latency = time.monotonic() - began
        until = time.monotonic() + 4
        while time.monotonic() < until:
            block = response.read(4096)
            if not block:
                raise RuntimeError("stream closed early")
            received += len(block)
        if received < 20000:
            raise RuntimeError("insufficient audio received")
        return latency, received
    finally:
        client.close()


with concurrent.futures.ThreadPoolExecutor(count) as pool:
    results = list(pool.map(listen, range(count)))
print(json.dumps({"listeners": count, "seconds": 4, "slowest_first_kib_ms": round(max(results)[0]*1000),
                  "minimum_bytes": min(size for _, size in results)}))
