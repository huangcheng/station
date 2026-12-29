"""Called by STATION_TEST_MANAGED=1 scripts/e2e-cluster.sh with generated audio."""
import http.client
import json
import sys
import time


def request(mode=None, token=sys.argv[2], removed=None):
    lease = {"mode": mode}
    if removed is not None:
        lease["removed"] = removed
    conn = http.client.HTTPConnection("127.0.0.1", 18022, timeout=3)
    try:
        conn.request("PUT" if mode else "GET", "/network/lease" if mode else "/network",
                     json.dumps(lease) if mode else None, {"Authorization": "Bearer " + token})
        result = conn.getresponse()
        if result.status != 200:
            return result.status
        return json.load(result)
    finally:
        conn.close()


def stream():
    conn = http.client.HTTPConnection("127.0.0.1", int(sys.argv[1]), timeout=5)
    conn.request("GET", "/playout")
    return conn.getresponse()


def wait_for(predicate):
    for _ in range(40):
        try:
            if predicate(request()):
                return
        except ConnectionRefusedError:
            pass
        time.sleep(0.25)
    raise RuntimeError("State failed to converge: " + str(request()))


def isolated(snapshot):
    return snapshot["edge"]["mode"] == "isolated" and not any(p["connected"] for p in snapshot["peers"])


wait_for(isolated)
assert request("active", "incorrect") == 401
assert request("unknown") == 400
assert isolated(request())
assert request("active")["mode"] == "active"
wait_for(lambda s: any(m["mount"] == "/playout" for m in s["mounts"]))
with stream() as listener:
    assert listener.status == 200 and len(listener.read(4096)) == 4096
    report = request("draining")
    assert report["mode"] == "draining" and report["listeners"] == 1
    with stream() as refused:
        assert refused.status == 503
    assert len(listener.read(96000)) == 96000
    assert request()["edge"]["listeners"] == 1
wait_for(lambda s: s["edge"]["listeners"] == 0)
assert request("active")["mode"] == "active"
with stream() as resumed:
    assert resumed.status == 200
    assert request("isolated")["mode"] == "isolated"
    wait_for(isolated)
    wait_for(lambda s: s["edge"]["listeners"] == 0)
assert request("active")["mode"] == "active"
wait_for(lambda s: any(p["connected"] for p in s["peers"]))
# A managed node must drop an already active peer when the fleet changes.
assert request("active", removed=["b@localhost"]) == 409
assert request("active", removed=["a@localhost"])["mode"] == "active"
wait_for(lambda s: s["removed"] == ["a@localhost"] and not s["peers"] and
         not any(m["owner"] == "a@localhost" for m in s["mounts"]))
assert request("active", removed=[])["mode"] == "active"
wait_for(lambda s: not s["removed"] and any(p["connected"] for p in s["peers"]))
time.sleep(21)
wait_for(isolated)
print("Managed edge connected, drained, resumed, disconnected and expired")
