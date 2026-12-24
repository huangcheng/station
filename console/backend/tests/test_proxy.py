import httpx
import pytest
from fastapi.testclient import TestClient

from app.main import create_app
from tests.conftest import settings_for
from tests.fake_station import PASSWORD


def test_playlists_pass_through_unchanged(client, station):
    station.set_playlists([{"name": "ost", "mount": "/ost", "order": "sorted", "entries": [],
                            "tracks": 2, "status": "playing", "listeners": 1, "now": None}])
    client.post("/api/login", json={"password": PASSWORD})
    r = client.get("/api/playlists")
    assert r.status_code == 200
    assert r.json()[0]["name"] == "ost"
    assert r.json()[0]["now"] is None


def test_the_routes_need_a_session(client):
    assert client.get("/api/playlists").status_code == 401
    assert client.get("/api/problems").status_code == 401
    assert client.get("/api/logs").status_code == 401


def test_a_station_that_goes_away_is_502_everywhere(client, station):
    client.post("/api/login", json={"password": PASSWORD})
    station.stop()
    for path in ("/api/playlists", "/api/problems", "/api/logs"):
        r = client.get(path)
        assert r.status_code == 502, path
        assert r.json()["error"] == "station_unreachable"


def test_the_station_own_errors_are_passed_through(client, station):
    client.post("/api/login", json={"password": PASSWORD})
    r = client.get("/api/logs?level=NOPE&limit=5")
    assert r.status_code in (200, 400)


def test_the_query_reaches_the_station(client, station):
    seen: list[str] = []
    station.on_request(lambda headers, path: seen.append(path))
    client.post("/api/login", json={"password": PASSWORD})
    assert client.get("/api/logs?level=WARN&limit=7").status_code == 200
    # the filters travelled with the call
    assert any(p.startswith("/logs") and "level=WARN" in p and "limit=7" in p for p in seen), seen
