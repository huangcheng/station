from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import importlib.util
from pathlib import Path
import subprocess
import sys
import time

import httpx
from fastapi.testclient import TestClient
import pytest

from app import devices
from app.main import create_app
from tests.conftest import settings_for
from tests.test_cluster import login

NODE = dict(node="remote@studio", role="hybrid")


def enroll(c, node=NODE):
    login(c)
    ticket = c.post("/api/cluster/invite", json=dict(node, paired=True)).raise_for_status().json()
    token = {"Authorization": "Bearer " + ticket["token"]}
    claim = c.post("/api/edge/claim", json=node, headers=token).raise_for_status().json()
    assert c.post("/api/edge/claim", json=node, headers=token).status_code == 401
    key = {"Authorization": "Bearer " + claim["credential"]}
    return ticket, claim["code"], key


def approve(c):
    _, code, key = enroll(c)
    c.post("/api/cluster/1/approve", json=dict(revision=2, code=code)).raise_for_status()
    c.post("/api/edge/heartbeat", headers=key,
           json=dict(NODE, mode="active", listeners=0, metrics=dict(manage=True))).raise_for_status()
    return key


def test_pairing_attempt_limit_and_package(station, tmp_path):
    with TestClient(create_app(settings_for(station.url))) as c:
        ticket, code, key = enroll(c)
        package = c.get("/api/edge/installer").raise_for_status().content
        assert hashlib.sha256(package).hexdigest() == ticket["sha256"]
        assert ticket["token"].encode() not in package
        archive = tmp_path / "package"
        archive.write_bytes(package)
        unit = subprocess.check_output([sys.executable, archive, "https://radio.example.com",
                                        "--manage", "--allow-root", "/media/test"])
        assert b"--manage --allow-root /media/test" in unit
        assert len(code) == 8 and code not in c.get("/api/cluster").text
        assert c.post("/api/edge/work", json=NODE, headers=key).status_code == 403
        for _ in range(5):
            assert c.post("/api/cluster/1/approve", json=dict(revision=2)).status_code == 409
        assert c.post("/api/cluster/1/approve", json=dict(revision=2, code=code)).status_code == 409
        c.post("/api/cluster/1/revoke", json=dict(revision=2)).raise_for_status()
        _, code, _ = enroll(c)
        with c.app.state.store.transaction() as db:
            db.execute("UPDATE membership SET expires=0")
        assert c.post("/api/cluster/2/approve", json=dict(revision=2, code=code)).status_code == 409


def test_member_bound_single_delivery_and_expiry(station, monkeypatch):
    with TestClient(create_app(settings_for(station.url))) as c, ThreadPoolExecutor(2) as pool:
        key = approve(c)
        url = "/api/devices/1/playlists/test/skip"

        def poll(**extra):
            return c.post("/api/edge/work", json=dict(NODE, **extra), headers=key)

        assert poll(node="other@studio").status_code == 401
        assert c.put("/api/devices/1/network/lease", json={}).status_code == 404
        assert c.request("DELETE", "/api/devices/1/library/tracks", json={}).status_code == 404
        assert c.get("/api/devices").json()[0]["ready"]
        with c.app.state.store.transaction() as db:
            db.execute("UPDATE membership SET seen=?", (int(time.time())-60,))
        assert c.post(url).status_code == 409
        c.post("/api/edge/heartbeat", headers=key,
               json=dict(NODE, mode="active", listeners=0)).raise_for_status()
        with c.app.state.store.transaction() as db:
            db.execute("DELETE FROM reports")
        assert c.post(url).status_code == 409
        c.post("/api/edge/heartbeat", headers=key,
               json=dict(NODE, mode="active", listeners=0, metrics=dict(manage=True))).raise_for_status()
        waiting = pool.submit(c.post, url)
        packet = poll().raise_for_status().json()
        assert packet["command"]["path"] == "/playlists/test/skip"
        assert packet["command"]["method"] == "POST"
        nonce = packet["nonce"]
        assert poll(result=dict(nonce=nonce, status=204)).status_code == 409
        assert poll(confirm=nonce).json() == {"confirmed": nonce}
        assert poll(confirm=nonce).status_code == 409
        result = dict(nonce=nonce, status=204)
        assert poll(result=result).status_code == 200
        assert waiting.result(timeout=2).status_code == 204
        assert poll(result=result).status_code == 409
        monkeypatch.setattr(devices, "TIMEOUT", 0.4)
        waiting = pool.submit(c.post, url)
        packet = poll().raise_for_status().json()
        assert waiting.result(timeout=2).status_code == 504
        assert poll(confirm=packet["nonce"]).status_code == 409
        assert not c.app.state.bridge.pending
        monkeypatch.setattr(devices, "TIMEOUT", 2)
        pending = pool.submit(c.post, url)
        packet = poll().raise_for_status().json()
        c.post("/api/cluster/1/drain", json=dict(revision=3)).raise_for_status()
        assert poll(confirm=packet["nonce"]).status_code == 403
        assert pending.result(timeout=4).status_code == 504
        assert c.post(url).status_code == 403
        assert not c.get("/api/devices").json()[0]["ready"]
        c.post("/api/cluster/1/revoke", json=dict(revision=4)).raise_for_status()
        assert poll().status_code == 401


def test_task_registration_approval_and_exact_plan(station, tmp_path):
    spec = importlib.util.spec_from_file_location("task", Path(__file__).resolve().parents[3] / "scripts/fleet-task.py")
    task = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(task)
    with TestClient(create_app(settings_for(station.url))) as c:
        approve(c)
        db = c.app.state.store.db
        source = tmp_path / "source"
        source.mkdir()
        (source / "generated.wav").write_bytes(b"test fixture")
        destination = tmp_path / "remote"
        plan = dict(member_id=1, node=NODE["node"], label="Test library", kind="Publish",
                    source=str(source), destination=str(destination))
        task.execute(db, plan)
        response = c.get("/api/fleet").raise_for_status()
        assert str(source) not in response.text
        request = response.json()["tasks"][0]
        assert request["status"] == "Ready"
        c.post("/api/fleet/1/task", json=request).raise_for_status()
        assert c.post("/api/fleet/1/task", json=request).status_code == 409
        with pytest.raises(ValueError):
            task.execute(db, dict(plan, destination=str(source)), True)
        task.execute(db, plan, True)
        assert (destination / "generated.wav").read_bytes() == b"test fixture"
        with pytest.raises(ValueError):
            task.execute(db, plan, True)
        plan = dict(plan, kind="Upgrade")
        task.execute(db, plan)
        with db:
            db.execute("UPDATE fleet_tasks SET status='Requested', requested=?,membership_revision=3", (int(time.time()),))
        with pytest.raises(ValueError, match="maintenance"):
            task.execute(db, plan, True)
        now = int(time.time())
        with db:
            db.execute("UPDATE membership SET phase='draining',mode='draining',seen=?", (now,))
            db.execute("INSERT INTO profiles VALUES (?,?)", (NODE["node"], json.dumps(dict(maintenance_until=now+600))))
            db.execute("INSERT INTO samples VALUES (?, 'gateway',0,'[]')", (now,))
            db.execute("UPDATE reports SET data=?", (json.dumps(dict(hosted=1, peers=["gateway"])),))
            with pytest.raises(ValueError, match="maintenance"):
                task.ready(db, plan, now, True)
            db.execute("UPDATE reports SET data=?", (json.dumps(dict(hosted=0, peers=["gateway"])),))
            task.ready(db, plan, now, True)
            assert db.execute("SELECT status FROM fleet_tasks").fetchone()[0] == "Running"


def test_standby_reconciles_using_device_revision(station, tmp_path, monkeypatch):
    settings = settings_for(station.url)
    settings.database = str(tmp_path / "state")
    requests = []
    selections = [{"type": "genre", "value": "Jazz"}]

    async def gateway(path):
        assert path == "/playlists/city"
        return httpx.Response(200, json=dict(order="sorted", entries=selections),
                              request=httpx.Request("GET", "http://gateway" + path))

    async def send(state, identity, command):
        assert identity == 1
        requests.append(command)
        data = {"/playlists/preview": {"tracks": 2}, "/playlists/spare": dict(
            revision="123", entries=[], order="shuffle")}[command["path"]]
        return devices.Result(nonce="x"*32, status=200, body=data)

    with TestClient(create_app(settings)) as c:
        approve(c)
        state = c.app.state
        monkeypatch.setattr(state.station, "get", gateway)
        monkeypatch.setattr(state.bridge, "send", send)
        payload = dict(revision=0, source="city", target="spare")
        c.put("/api/devices/1/standby", json=payload).raise_for_status()
        assert c.put("/api/devices/1/standby", json=payload).status_code == 409
        c.portal.call(devices.update_schedule, state, 1)
        assert requests[-1]["method"] == "PUT"
        assert requests[-1]["body"] == dict(name="spare", order="sorted", entries=selections, revision="123")
        assert requests[-1]["program_revision"] == 1
        assert c.get("/api/devices/1/schedule").json()["status"] == "Following /city on /spare"
        selections[0]["type"] = "folder"
        requests.clear()
        c.portal.call(devices.update_schedule, state, 1)
        assert requests == []
        assert c.put("/api/devices/1/playlists/spare", json={}).status_code == 409
        c.post("/api/cluster/1/revoke", json=dict(revision=3)).raise_for_status()
        assert devices.schedule(state, 1)["revision"] == 0


def test_agent_switch_is_scoped_expires_and_requires_acknowledgement(station, tmp_path):
    settings = settings_for(station.url)
    settings.database = str(tmp_path / "updates.db")
    station.network.update(node="a@radio", peers=[dict(NODE, connected=True, configured=True)])
    path = "/api/fleet/1/agent"
    old, new = "a" * 64, "b" * 64
    change = dict(action="upgrade", current=old, target=new, revision=3)

    def report(**info):
        body = dict(NODE, mode="active", listeners=0, metrics=dict(agent=info))
        return c.post("/api/edge/heartbeat", headers=key, json=body).raise_for_status().json()

    def status():
        return c.get("/api/fleet").raise_for_status().json()["agent_updates"][0]["status"]

    with TestClient(create_app(settings)) as c:
        key = approve(c)
        assert c.post(path, json=change).status_code == 409
        report(current=old, staged=new)
        for field in (dict(revision=1), dict(current=new), dict(target="c"*64), dict(action="rollback")):
            assert c.post(path, json=dict(change, **field)).status_code == 409
        assert c.post(path, json=dict(change, target="../run")).status_code == 422
        station.network["peers"][0]["connected"] = False
        assert c.post(path, json=change).status_code == 409
        station.network["peers"][0]["connected"] = True
        c.post(path, json=change).raise_for_status()
        assert status() == "Queued"
        assert c.post(path, json=change).status_code == 409
        assert "agent" not in report(current=old, staged="c"*64)
        assert status() == "Unconfirmed"
        report(current=old, staged=new)
        c.post(path, json=change).raise_for_status()
    with TestClient(create_app(settings)) as c:
        login(c)
        job = report(current=old, staged=new)["agent"]
        assert job["current"] == old and job["target"] == new
        assert "agent" not in report(current=old, staged=new)
        assert c.post(path, json=change).status_code == 409
        report(current=new, previous=old, applied="0"*32)
        assert status() == "Checking"
        report(current=new, previous=old, applied=job["id"])
        assert status() == "Confirmed"
        back = dict(change, current=new, target=old, action="rollback")
        c.post(path, json=back).raise_for_status()
        job = report(current=new, previous=old)["agent"]
        report(current=new, previous=old, failed=job["id"])
        assert status() == "Restored"
        c.post(path, json=back).raise_for_status()
        with c.app.state.store.transaction() as db:
            db.execute("UPDATE agent_updates SET requested=requested-61")
        assert "agent" not in report(current=new, previous=old)
        assert status() == "Unconfirmed"
        c.post(path, json=back).raise_for_status()
        c.post("/api/cluster/1/drain", json=dict(revision=3)).raise_for_status()
        assert "agent" not in report(current=new, previous=old)
        assert status() == "Unconfirmed"
        c.post("/api/cluster/1/revoke", json=dict(revision=4)).raise_for_status()
        assert "agent_updates" not in c.get("/api/fleet").json()
