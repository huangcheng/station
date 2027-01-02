"""Full loopback Console → HTTPS agent → OTP test for scripts/e2e-cluster.sh."""
from contextlib import contextmanager
import hashlib
import os
import signal
from pathlib import Path
import secrets
import ssl
import subprocess
import sys
import time

import httpx

work = Path(sys.argv[1]).resolve()
password = sys.argv[2]
cert, key = work / "cert.pem", work / "key.pem"
url = "https://127.0.0.1:18023"


@contextmanager
def process(args, **kwargs):
    child = subprocess.Popen([sys.executable, *args], start_new_session=True, **kwargs)
    try:
        yield child
    finally:
        if child.poll() is None:
            child.terminate()
        child.wait(timeout=10)


def wait_for(check):
    for _ in range(80):
        try:
            if check():
                return
        except httpx.ConnectError:
            pass
        time.sleep(0.25)
    raise TimeoutError("Cluster failed to converge")


def tone(name, data, *tones):
    capture = work / (name + ".mp3")
    capture.write_bytes(data)
    subprocess.run([sys.executable, Path(__file__).with_name("check-tone.py"), capture, *tones], check=True)


def exercise(c, console):
    wait_for(lambda: c.get("/api/health").status_code == 200)
    c.post("/api/login", json={"username": "admin", "password": password}).raise_for_status()
    assert c.post("/api/cluster/invite", json={"node": "a@localhost"}).status_code == 409
    ticket = c.post("/api/cluster/invite", json={"node": "b@localhost", "role": "hybrid", "paired": True}).raise_for_status().json()
    state = work / "agent.json"

    def status():
        return c.get("/api/cluster").raise_for_status().json()

    def member():
        return status()["members"][0]

    def change(action):
        edge = member()
        c.post(f"/api/cluster/{edge['id']}/{action}", json={"revision": edge["revision"]}).raise_for_status()

    agent = Path(__file__).with_name("station-edge.py")
    command = [agent, url, "--port", "18022", "--state", state, "--manage", "--allow-root", str(work / "album")]
    env = dict(os.environ, STATION_ADMIN_PASSWORD=password, SSL_CERT_FILE=str(cert))
    claim = subprocess.run([sys.executable, *command, "--claim-only"], stdout=subprocess.PIPE, env=env, check=True, timeout=15,
                   input=(ticket["token"] + "\n").encode())
    runner = work / "agent-runner.py"
    runner.write_bytes(agent.with_name("agent-runner.py").read_bytes())
    (work / "agent.py").write_bytes(agent.read_bytes())
    with process([runner, *command[1:]], env=dict(env, STATE_DIRECTORY=str(work))) as child:
        wait_for(lambda: member()["mode"] == "isolated")
        assert member()["phase"] == "pending" and state.stat().st_mode & 0o777 == 0o600
        assert member()["paired"]
        approval = f"/api/cluster/{member()['id']}/approve"
        revision = member()["revision"]
        assert c.post(approval, json=dict(revision=revision)).status_code == 409
        code = claim.stdout.decode().split("Pairing code: ")[1][:8]
        c.post(approval, json=dict(revision=revision, code=code)).raise_for_status()
        wait_for(lambda: member()["mode"] == "active" and any(
            p["connected"] for p in status()["network"]["peers"]))
        assert member()["role"] == "hybrid"
        wait_for(lambda: any(m["owner"] == "b@localhost" and m["mount"] == "/album"
                             for m in status()["network"]["mounts"]))
        metrics = c.get("/api/fleet").raise_for_status().json()["members"]["b@localhost"]["metrics"]
        assert metrics["memory_bytes"] > 0 and metrics["uptime"] >= 0 and metrics["version"]
        assert metrics["rtt_ms"] is not None and "/album" in metrics["mounts"]
        device = c.get("/api/devices").raise_for_status().json()[0]
        assert device["ready"] and device["node"] == "b@localhost"
        prefix = f"/api/devices/{device['id']}"
        roots = c.get(prefix + "/library/roots").raise_for_status().json()
        assert roots["allowed"] == [str(work / "album")]
        c.put(prefix + "/library/roots", json=dict(roots=roots["allowed"],
                                                  revision=roots["revision"])).raise_for_status()
        wait_for(lambda: c.get(prefix + "/library/tracks").raise_for_status().json())
        draft = dict(name="device-test", order="sorted", entries=[dict(type="folder", value=roots["allowed"][0])])
        playlists = prefix + "/playlists"
        target = playlists + "/device-test"
        assert c.post(playlists + "/preview", json=draft).raise_for_status().json()["tracks"] == 1
        assert c.post(playlists, json=draft).raise_for_status().status_code == 201
        wait_for(lambda: any(m["mount"] == "/device-test" and m["owner"] == "b@localhost"
                             for m in status()["network"]["mounts"]))
        with httpx.stream("GET", "http://127.0.0.1:18001/device-test", timeout=10) as stream:
            capture = work / "device-test.mp3"
            capture.write_bytes(next(stream.raise_for_status().iter_bytes(chunk_size=48000)))
            subprocess.run([sys.executable, Path(__file__).with_name("check-tone.py"), capture, "880"], check=True)
        draft.update(revision=c.get(target).raise_for_status().json()["revision"], order="shuffle")
        c.put(target, json=draft).raise_for_status()
        assert c.put(target, json=draft).status_code == 409
        c.post(target + "/skip").raise_for_status()
        program = dict(playlist="device-test", enabled=False, timezone="UTC", revision=0,
                       daily=[dict(start="00:00", entries=draft["entries"])])
        c.post(prefix + "/schedule/preview", json=program).raise_for_status()
        c.put(prefix + "/schedule", json=program).raise_for_status()
        assert c.put(prefix + "/schedule", json=program).status_code == 409
        assert c.get(prefix + "/schedule").json()["revision"] == 1
        current = c.get(target).raise_for_status().json()
        assert current["order"] == "shuffle"
        c.request("DELETE", target, json={"revision": current["revision"]}).raise_for_status()
        wait_for(lambda: all(m["mount"] != "/device-test" for m in status()["network"]["mounts"]))
        assert "/album" in c.get("/api/routes").raise_for_status().json()["known"]
        c.put("/api/routes", json=dict(name="fm", label="FM", primary="/album", standby="/playout",
                                       enabled=True, revision=0)).raise_for_status()
        def destination():
            return c.get("/api/tune/fm").headers.get("location")

        def observed():
            snapshot = c.get("/api/network").raise_for_status().json()
            return {m["mount"]: (m["owner"], m["listeners"]) for m in snapshot["mounts"]}

        rule = c.get("/api/routes").raise_for_status().json()["rules"][0]
        assert rule["recovery"] == {"owner": "b@localhost", "target": "/playout", "reason": "Standby"}
        assert destination() == "/album"
        def fleet():
            return c.get("/api/fleet").raise_for_status().json()

        def current():
            return fleet()["members"]["b@localhost"]["metrics"]["agent"]

        def stage(data):
            build = hashlib.sha256(data).hexdigest()
            (work / (build + ".py")).write_bytes(data)
            (work / "staged").write_text(build)
            wait_for(lambda: current().get("staged") == build)
            return build

        def switch(action, target, expected):
            old = current()["current"]
            body = dict(revision=member()["revision"], action=action, current=old, target=target)
            with httpx.stream("GET", "http://127.0.0.1:18001/album", timeout=6) as response:
                listener = response.raise_for_status().iter_bytes(chunk_size=8192)
                capture = bytearray(next(listener))
                c.post(f"/api/fleet/{device['id']}/agent", json=body).raise_for_status()
                deadline = time.monotonic() + 28
                while True:
                    capture.extend(next(listener))
                    assert time.monotonic() < deadline
                    update = fleet()["agent_updates"][0]
                    assert update["target"] == target
                    if update["status"] == expected:
                        break
                    assert update["status"] in ("Queued", "Checking")
                assert current()["current"] == (target if expected == "Confirmed" else old)
                assert member()["mode"] == "active"
                assert observed()["/album"] == ("b@localhost", 1)
                tone("agent-" + action, capture, "880")
            print("Agent", action, expected, "while listening", flush=True)

        base = current()["current"]
        switch("upgrade", stage(agent.read_bytes() + b"\n# Test release\n"), "Confirmed")
        switch("rollback", base, "Confirmed")
        switch("upgrade", stage(b"raise SystemExit(2)\n"), "Restored")
        switch("upgrade", stage(b"import time\ntime.sleep(60)\n"), "Restored")
        assert child.poll() is None

        # Hold the test Console longer than the lease. Renewals time out,
        # local listeners close and the gateway listener moves to fallback.
        with httpx.stream("GET", "http://127.0.0.1:18001/album", timeout=8) as response:
            audio = response.raise_for_status().iter_bytes(chunk_size=16384)
            capture = bytearray(next(audio))
            console.send_signal(signal.SIGSTOP)
            try:
                end = time.monotonic() + 24
                while time.monotonic() < end:
                    capture.extend(next(audio))
                local = httpx.get("http://127.0.0.1:18022/network",
                                  headers={"Authorization": "Bearer " + password}).raise_for_status().json()
                assert local["edge"]["mode"] == "isolated"
                assert not any(p["connected"] for p in local["peers"])
                for _ in range(5):
                    capture.extend(next(audio))
                tone("console-outage", capture, "880", "440")
            finally:
                console.send_signal(signal.SIGCONT)
        wait_for(lambda: member()["mode"] == "active" and destination() == "/album"
                 and observed().get("/album") == ("b@localhost", 0))
        with httpx.stream("GET", "http://127.0.0.1:18001" + destination(), timeout=8) as recovered:
            tone("restored-route", next(recovered.raise_for_status().iter_bytes(chunk_size=48000)), "880")
        print("Lease expired and routed playback recovered after Console outage", flush=True)

        change("drain")
        wait_for(lambda: member()["mode"] == "draining")
        with httpx.stream("GET", "http://127.0.0.1:18002/playout") as refused:
            assert refused.status_code == 503
        # Hybrid drain preserves the origin for listeners on another gateway.
        with httpx.stream("GET", "http://127.0.0.1:18001/album") as album:
            assert album.status_code == 200 and next(album.iter_bytes())
        change("resume")
        wait_for(lambda: member()["mode"] == "active")
        with httpx.stream("GET", "http://127.0.0.1:18002/playout") as stream, \
                httpx.stream("GET", "http://127.0.0.1:18001/album") as remote:
            assert remote.status_code == 200
            listener = remote.iter_bytes(chunk_size=48000)
            before = next(listener)
            audio = stream.iter_bytes()
            assert stream.status_code == 200 and next(audio)
            wait_for(lambda: observed().get("/album") == ("b@localhost", 1))
            change("revoke")
            assert child.wait(timeout=12) == 1
            # The server must close the listener itself. Bound the read
            # even if an implementation keeps sending audio indefinitely.
            deadline = time.monotonic() + 5
            for _ in audio:
                assert time.monotonic() < deadline
            # The listener on A stays on its original socket and falls back
            # to A's local source. Read past all bytes buffered before revoke.
            after = b"".join(next(listener) for _ in range(8))
            wait_for(lambda: observed() == {"/playout": ("a@localhost", 1)})
            capture = work / "hybrid-fallback.mp3"
            capture.write_bytes(before + after)
            subprocess.run([sys.executable, Path(__file__).with_name("check-tone.py"),
                            capture, "880", "440"], check=True)
        edge = httpx.get("http://127.0.0.1:18022/network",
                         headers={"Authorization": "Bearer " + password}).raise_for_status().json()
        assert edge["edge"]["mode"] == "isolated"
        assert not any(p["connected"] for p in edge["peers"])
        assert member()["phase"] == "revoked"
        wait_for(lambda: observed() == {"/playout": ("a@localhost", 0)})
        wait_for(lambda: destination() == "/playout")
        removed = member()
        c.post("/api/cluster/remove", json={
            "node": removed["node"], "member_id": removed["id"],
            "revision": removed["revision"], "mounts": [], "record_only": False,
        }).raise_for_status()
        assert status()["members"] == []
        assert status()["network"]["removed"] == ["b@localhost"]
        assert status()["network"]["peers"] == []
        assert status()["events"][0]["action"] == "remove"
        # A fresh invitation cannot re-enable a peer before operator approval.
        ticket = c.post("/api/cluster/invite", json={"node": "b@localhost", "role": "hybrid"}).raise_for_status().json()
        assert status()["network"]["removed"] == ["b@localhost"]

    # Enroll again, then remove a live origin directly. Pause renewal so
    # the gateway must disconnect it before the agent sees a rejected grant.
    command = [agent, url, "--port", "18022", "--state", work / "rejoined.json"]
    subprocess.run([sys.executable, *command, "--claim-only"], env=env, check=True, timeout=15,
                   input=(ticket["token"] + "\n").encode())
    with process(command, env=env):
        wait_for(lambda: member()["mode"] == "isolated")
        assert status()["network"]["removed"] == ["b@localhost"]
        change("approve")
        wait_for(lambda: any(m["owner"] == "b@localhost" and m["mount"] == "/album"
                             for m in status()["network"]["mounts"]))
        assert status()["network"]["removed"] == []
        wait_for(lambda: destination() == "/album")
        wait_for(lambda: observed().get("/album") == ("b@localhost", 0))
        switches = c.get("/api/operations").raise_for_status().json()["switches"]
        assert [s["selected"] for s in switches[:3]] == ["/album", "/playout", "/album"]
        active = member()
    assert active["phase"] == "active" and active["id"] != removed["id"]
    c.post("/api/cluster/remove", json={
        "node": active["node"], "member_id": active["id"], "revision": active["revision"],
        "mounts": ["/album"], "record_only": False,
    }).raise_for_status()
    # Outlast a five-second retry while the other node still holds its lease.
    time.sleep(6)
    # pg can observe a retry between nodeup and the policy disconnect.
    # Require exclusion throughout and sustained disconnection on both
    # sides before the agent lease could expire on its own.
    consecutive = 0
    for _ in range(12):
        gateway = status()
        assert gateway["members"] == [] and gateway["network"]["removed"] == ["b@localhost"]
        assert not any(m["owner"] == "b@localhost" for m in gateway["network"]["mounts"])
        edge = httpx.get("http://127.0.0.1:18022/network",
                         headers={"Authorization": "Bearer " + password}).raise_for_status().json()
        assert edge["edge"]["mode"] == "active"
        assert any(m["mount"] == "/album" for m in edge["mounts"])
        if gateway["network"]["peers"] or any(p["connected"] for p in edge["peers"]):
            consecutive = 0
        else:
            consecutive += 1
            if consecutive == 3:
                break
        time.sleep(0.12)
    assert consecutive == 3, (gateway["network"]["peers"], edge["peers"])
    wait_for(lambda: destination() == "/playout")
    print("Console, HTTPS agent and two releases completed the membership lifecycle")


subprocess.run(["openssl", "req", "-newkey", "rsa:2048", "-x509", "-nodes", "-days", "1",
                "-keyout", key, "-out", cert, "-subj", "/CN=localhost",
                "-addext", "subjectAltName=IP:127.0.0.1"], check=True, stderr=subprocess.PIPE)
with process(["-m", "uvicorn", "app.main:create_app", "--factory", "--host", "127.0.0.1",
              "--port", "18023", "--ssl-keyfile", key, "--ssl-certfile", cert, "--log-level", "warning"],
             env=dict(os.environ, STATION_URL="http://127.0.0.1:18021", STATION_ADMIN_PASSWORD=password,
                      SESSION_SECRET=secrets.token_urlsafe(32), CONSOLE_USERNAME="admin",
                      CONSOLE_DATABASE=str(work / "console.db"), CONSOLE_ACCOUNTS="[]",
                      CONSOLE_ADMIN_TOTP="", OTEL_EXPORTER_OTLP_ENDPOINT="")) as console:
    with httpx.Client(base_url=url, timeout=22, verify=ssl.create_default_context(cafile=str(cert))) as client:
        exercise(client, console)
