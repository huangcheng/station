from concurrent.futures import ThreadPoolExecutor
import time

from fastapi.testclient import TestClient
from app.main import create_app
from tests.conftest import settings_for
from tests.fake_station import PASSWORD


def login(c):
    assert c.post("/api/login", json={"username": "cheng", "password": PASSWORD}).status_code == 204


def test_membership_lifecycle_and_restart(station, tmp_path):
    settings = settings_for(station.url)
    settings.database = str(tmp_path / "db")
    body = {"node": "edge@radio"}
    with TestClient(create_app(settings)) as c:
        assert c.get("/api/cluster").status_code == 401
        login(c)
        invitation = c.post("/api/cluster/invite", json=body)
        assert invitation.status_code == 201
        ticket = invitation.json()["token"]
        assert ticket not in c.get("/api/cluster").text
        assert c.post("/api/cluster/invite", json=body).status_code == 409
        assert c.post("/api/cluster/1/approve", json={"revision": 1}).status_code == 409
        headers = {"Authorization": "Bearer " + ticket}
        c.cookies.clear()
        assert c.post("/api/edge/claim", headers=headers, json={"node": "other@radio"}).status_code == 401

        def claim(_):
            return c.post("/api/edge/claim", headers=headers, json=body)

        with ThreadPoolExecutor(2) as pool:
            results = list(pool.map(claim, range(2)))
        assert sorted(r.status_code for r in results) == [200, 401]
        token = next(r.json()["credential"] for r in results if r.status_code == 200)
        auth = {"Authorization": "Bearer " + token}
        report = {**body, "mode": "isolated", "listeners": 0}
        assert c.post("/api/edge/heartbeat", json=report, headers=auth).json()["mode"] == "isolated"
        assert c.post("/api/cluster/1/approve", json={"revision": 2}, headers=auth).status_code == 401
        login(c)
        assert c.post("/api/cluster/1/approve", json={"revision": 2}).status_code == 200
        assert c.post("/api/edge/heartbeat", json=report, headers=auth).json()["mode"] == "active"
    with TestClient(create_app(settings)) as c:
        login(c)
        assert c.post("/api/cluster/1/drain", json={"revision": 2}).status_code == 409
        assert c.post("/api/cluster/1/drain", json={"revision": 3}).status_code == 200
        report.update(mode="active", listeners=3)
        assert c.post("/api/edge/heartbeat", json=report, headers=auth).json()["mode"] == "draining"
        row = c.get("/api/cluster").json()["members"][0]
        assert row["listeners"] == 3 and row["phase"] == "draining" and row["mode"] == "active"
        with c.app.state.store.transaction() as db:
            db.execute("UPDATE membership SET seen=?", (int(time.time())-60,))
        row = c.get("/api/cluster").json()["members"][0]
        assert row["listeners"] is None and not row["fresh"]
        assert c.post("/api/cluster/1/resume", json={"revision": 4}).status_code == 200
        assert c.post("/api/cluster/1/revoke", json={"revision": 5}).status_code == 200
        assert c.post("/api/edge/heartbeat", json=report, headers=auth).status_code == 401
        assert c.post("/api/cluster/1/resume", json={"revision": 6}).status_code == 409
        response = c.get("/api/cluster")
        assert ticket not in response.text and token not in response.text
        assert response.json()["events"][0]["actor"] == "cheng"
        assert c.post("/api/cluster/invite", json=body).status_code == 201
        assert c.post("/api/cluster/1/revoke", json={"revision": 1}).status_code == 409


def test_expired_invite_and_role_boundary(station):
    config = settings_for(station.url)
    config.observer_password = "view"
    config.accounts = [dict(username="dj", password="dj-pass", role="dj", mounts=["/live"])]
    with TestClient(create_app(config)) as c:
        login(c)
        node = {"node": "host@radio"}
        ticket = c.post("/api/cluster/invite", json=node).json()["token"]
        with c.app.state.store.transaction() as db:
            db.execute("UPDATE membership SET expires=0")
        assert c.post("/api/edge/claim", headers={"Authorization": "Bearer " + ticket}, json=node).status_code == 401
        assert c.get("/api/cluster").json()["members"][0]["phase"] == "expired"
        for username, password in [("observer", "view"), ("dj", "dj-pass")]:
            assert c.post("/api/login", json={"username": username, "password": password}).status_code == 204
            assert c.get("/api/cluster").status_code == 403
            assert c.post("/api/cluster/invite", json=node).status_code == 403
            assert c.post("/api/cluster/1/approve", json={"revision": 1}).status_code == 403


def test_role_is_bound_to_claim_and_each_grant(station):
    with TestClient(create_app(settings_for(station.url))) as c:
        login(c)
        for role in ("origin", "hybrid"):
            body = {"node": role + "@radio", "role": role}
            issued = c.post("/api/cluster/invite", json=body).json()
            ticket = {"Authorization": "Bearer " + issued["token"]}
            assert c.post("/api/edge/claim", json={**body, "role": "edge"}, headers=ticket).status_code == 401
            claim = c.post("/api/edge/claim", json=body, headers=ticket).json()
            auth = {"Authorization": "Bearer " + claim["credential"]}
            row = next(r for r in c.get("/api/cluster").json()["members"] if r["node"] == body["node"])
            assert row["role"] == role
            path = f"/api/cluster/{row['id']}"
            assert c.post(path + "/approve", json={"revision": 2}).status_code == 200
            report = {**body, "mode": "isolated", "listeners": 0}
            assert c.post("/api/edge/heartbeat", json={**report, "role": "edge"}, headers=auth).status_code == 401
            assert c.post("/api/edge/heartbeat", json=report, headers=auth).json()["mode"] == "active"
            assert c.post(path + "/drain", json={"revision": 3}).status_code == (409 if role == "origin" else 200)
        assert c.post("/api/cluster/invite", json={"node": "new@radio", "role": "bad"}).status_code == 422
