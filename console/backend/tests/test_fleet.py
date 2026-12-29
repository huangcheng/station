import asyncio
import io
import struct
import threading
import time
import wave
from http.server import BaseHTTPRequestHandler, HTTPServer

from fastapi.testclient import TestClient

from app import monitor, routing
from app.main import create_app
from app.state import State
from tests.conftest import settings_for
from tests.test_operations import login


def test_incident_threshold_dedup_recovery_and_retention(tmp_path):
    db = State(str(tmp_path / "events"))
    with db.transaction() as conn:
        check = lambda at, issue: monitor.observe(conn, {"Audio /live": issue}, at, 2, set())
        assert not check(1, "Silence")
        opened = check(2, "Silence")[0]
        assert opened["opened"] == 1
        assert not check(3, "Silence")
    db.db.close()
    db = State(str(tmp_path / "events"))
    with db.transaction() as conn:
        assert not check(4, "Silence")
        assert check(5, None)[0]["id"] == opened["id"]
        assert not check(6, None)
        assert not monitor.observe(conn, {"Node peer": "Offline"}, 7, 1, {"Node peer"})
        assert conn.execute("SELECT delivery FROM incidents WHERE closed IS NULL").fetchone()[0] == "Maintenance"
        check(100*86400, None)
        assert conn.execute("SELECT count(*) FROM observations").fetchone()[0] == 1
        assert conn.execute("SELECT count(*) FROM incidents WHERE subject='Audio /live'").fetchone()[0] == 0


def test_probe_with_generated_audio():
    class Audio(BaseHTTPRequestHandler):
        def do_GET(self):
            buf = io.BytesIO()
            with wave.open(buf, "wb") as f:
                f.setparams((1, 2, 8000, 0, "NONE", ""))
                f.writeframes(struct.pack("<hh", 2000, -2000)*16000 if self.path == "/tone" else bytes(64000))
            self.send_response(200)
            self.send_header("Content-Type", "audio/wav")
            self.end_headers()
            self.wfile.write(buf.getvalue())
    with HTTPServer(("127.0.0.1", 0), Audio) as server:
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        try:
            url = f"http://127.0.0.1:{server.server_port}"
            assert asyncio.run(monitor.probe(url + "/quiet", -55)) == "Silence"
            assert asyncio.run(monitor.probe(url + "/tone", -55)) is None
            assert monitor.signal(bytes(40), -55) == "Stalled"
        finally:
            server.shutdown()
            thread.join()


def test_routing_window_failure_recovery_and_privacy(station, tmp_path):
    cfg = settings_for(station.url)
    cfg.database = str(tmp_path / "db")
    cfg.artwork_dir = str(tmp_path)
    (tmp_path / "fm.jpg").write_bytes(b"image fixture")
    now = int(time.time())
    rule = dict(name="fm", label="Station FM", primary="/main", standby="/backup", live="/dj",
                starts=now-20, ends=now+600, enabled=True, revision=0)
    sources = [dict(mount=m, owner="private@radio", hidden=False) for m in ("/main", "/backup", "/dj")]
    station.network.update(node="local@radio", mounts=sources)
    with TestClient(create_app(cfg), follow_redirects=False) as c:
        for path in ("operations", "routes", "fleet", "fleet/history?node=edge"):
            assert c.get("/api/" + path).status_code == 401
        assert c.put("/api/routes", json=rule).status_code == 401
        login(c)
        assert c.get("/api/routes").json()["known"] == ["/main", "/backup", "/dj"]
        assert c.put("/api/routes", json=dict(rule, primary="//external")).status_code == 422
        assert c.put("/api/routes", json=rule).json()["revision"] == 1
        assert c.put("/api/routes", json=rule).status_code == 409
        c.cookies.clear()
        assert c.get("/api/artwork/fm").content == b"image fixture"
        assert c.get("/api/tune/fm").headers["location"] == "/dj"
        sources[-1]["hidden"] = True
        routing.refresh(c.app.state, station.network)
        assert c.get("/api/tune/fm").headers["location"] == "/main"
        with c.app.state.store.transaction() as db:
            monitor.observe(db, {"Audio /main": "Silence"}, now, 1, set())
        routing.refresh(c.app.state)
        assert c.get("/api/tune/fm").headers["location"] == "/backup"
        assert "private" not in c.get("/api/channels").text
        assert "/main" not in c.get("/api/availability").text
        assert c.get("/api/availability").json()["status"] == "Degraded"
        with c.app.state.store.transaction() as db:
            monitor.observe(db, {"Audio /main": None}, now+1, 1, set())
        routing.refresh(c.app.state)
        assert c.get("/api/tune/fm").headers["location"] == "/main"
        routing.refresh(c.app.state, {"mounts": [sources[0], sources[0]]})
        assert c.get("/api/tune/fm").status_code == 503
        login(c)
        assert c.get("/api/operations").json()["switches"][0]["reason"] == "Unavailable"


def test_edge_reports_maintenance_capacity_and_freshness(station, tmp_path):
    cfg = settings_for(station.url)
    cfg.database = str(tmp_path / "db")
    cfg.public_origins = {"edge@radio": "https://east.radio.example.com"}
    node = dict(node="edge@radio")
    station.network.update(node="local@radio", peers=[dict(node, configured=True, connected=True)])
    with TestClient(create_app(cfg)) as c:
        login(c)
        ticket = c.post("/api/cluster/invite", json=node).json()["token"]
        key = c.post("/api/edge/claim", json=node, headers={"Authorization": "Bearer "+ticket}).json()["credential"]
        c.post("/api/cluster/1/approve", json={"revision": 2}).raise_for_status()
        report = dict(node, mode="active", listeners=3, metrics=dict(cpu=12.5, rtt_ms=18, mounts=["/fm"]))
        c.post("/api/edge/heartbeat", json=report, headers={"Authorization": "Bearer "+key}).raise_for_status()
        assert c.get("/api/fleet").json()["members"]["edge@radio"]["metrics"]["cpu"] == 12.5
        assert c.get("/api/fleet/history?node=edge@radio").json()[0]["rtt_ms"] == 18
        state = c.app.state
        routing.refresh(state, station.network)
        now = int(time.time())
        def eligible():
            return routing.edge(state, "/fm", "East", now)
        profile = dict(node, region="East", label="East studio", capacity=3)
        c.put("/api/fleet/profile", json=profile).raise_for_status()
        assert not eligible()
        profile["capacity"] = 4
        c.put("/api/fleet/profile", json=profile).raise_for_status()
        assert eligible() == cfg.public_origins["edge@radio"]
        assert not routing.edge(state, "/fm", "East", now+21)
        c.put("/api/fleet/profile", json=dict(profile, maintenance_until=now+300)).raise_for_status()
        assert not eligible()


def test_notifications_once_and_after_maintenance(monkeypatch, station):
    cfg = settings_for(station.url)
    cfg.probes = {"/main": "https://radio.example.com/main"}
    app = create_app(cfg)
    delivered = []
    values = iter(["Stalled", "Stalled", "Stalled", None, None])
    ticks = iter([101, 102, 103, 104, 105])

    async def probe(url, threshold):
        assert url == cfg.probes["/main"] and threshold == cfg.silence_db
        return next(values)

    async def deliver(settings, event):
        delivered.append(event)
        return "Webhook"

    monkeypatch.setattr(monitor, "probe", probe)
    monkeypatch.setattr(monitor, "deliver", deliver)
    from types import SimpleNamespace
    monkeypatch.setattr(monitor, "time", SimpleNamespace(time=lambda: next(ticks)))
    for _ in range(5):
        asyncio.run(monitor.check(app.state))
    assert [e["closed"] for e in delivered] == [None, 104]
    assert delivered[0]["id"] == delivered[1]["id"]
    with app.state.store.transaction() as db:
        values = {"Node a": "Missing heartbeat"}
        assert not monitor.observe(db, values, 106, 1, {"Node a"})
        assert monitor.observe(db, values, 107, 1, set())[0]["subject"] == "Node a"
        assert not monitor.observe(db, values, 108, 1, set())
    app.state.store.db.close()


def test_permissions_on_fleet_and_public_data(station):
    cfg = settings_for(station.url)
    cfg.observer_password = "readonly"
    cfg.accounts = [dict(username="dj", password="only-dj", role="dj", mounts=["/live"])]
    with TestClient(create_app(cfg)) as c:
        for path in ("availability", "channels"):
            assert c.get("/api/"+path).status_code == 200
        for name, password in [("observer", "readonly"), ("dj", "only-dj")]:
            c.post("/api/login", json=dict(username=name, password=password)).raise_for_status()
            for path in ("fleet", "operations", "routes"):
                assert c.get("/api/"+path).status_code == 403
            assert c.put("/api/routes", json={}).status_code == 403
            assert c.put("/api/fleet/profile", json={}).status_code == 403


def test_playlist_mirror_checks_assignment_role_and_revocation(station):
    cfg = settings_for(station.url)
    cfg.mirrors = {"backup@radio": "main"}
    station.set_playlists([dict(name="main", order="sorted", now={"ref": "private"},
                                entries=[{"type": "album", "value": "Show"}])])
    with TestClient(create_app(cfg)) as c:
        login(c)
        node = dict(node="backup@radio", role="origin")
        ticket = c.post("/api/cluster/invite", json=node).json()["token"]
        key = c.post("/api/edge/claim", json=node, headers={"Authorization": "Bearer "+ticket}).json()["credential"]
        auth = {"Authorization": "Bearer " + key}

        def selection():
            return c.post("/api/edge/playlist", json=node, headers=auth)
        assert selection().status_code == 403
        c.post("/api/cluster/1/approve", json={"revision": 2}).raise_for_status()
        c.post("/api/edge/heartbeat", json=dict(node, mode="active", listeners=0), headers=auth).raise_for_status()
        assert selection().json() == dict(source="main", order="sorted", entries=[{"type": "album", "value": "Show"}])
        station.set_playlists([dict(name="main", order="sorted", entries=[{"type": "folder", "value": "/private"}])])
        assert selection().status_code == 409
        c.post("/api/cluster/1/revoke", json={"revision": 3}).raise_for_status()
        assert selection().status_code == 403


def test_traffic_counts_adjacent_samples_and_skips_resets():
    import json

    def row(owner, count):
        return (json.dumps([dict(mount="/city", owner=owner, bytes_sent=count)]),)
    assert monitor.traffic([row("east", 5), row("east", None)]) is None
    assert monitor.traffic([row("east", 10), row("east", 10)]) == 0
    assert monitor.traffic([row("east", 5), row("east", 17), row("west", 74),
                            row("west", 1), row("west", 5)]) == 16
