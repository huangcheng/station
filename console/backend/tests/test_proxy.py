import httpx
import pytest
from fastapi.testclient import TestClient

from app.main import create_app
from tests.conftest import settings_for
from tests.fake_station import PASSWORD


def test_playlists_pass_through_unchanged(client, station):
    station.set_playlists([{"name": "ost", "mount": "/ost", "order": "sorted", "entries": [],
                            "tracks": 2, "status": "playing", "listeners": 1, "now": None}])
    client.post("/api/login", json={"username": "cheng", "password": PASSWORD})
    r = client.get("/api/playlists")
    assert r.status_code == 200
    assert r.json()[0]["name"] == "ost"
    assert r.json()[0]["now"] is None


def test_the_routes_need_a_session(client):
    assert client.get("/api/playlists").status_code == 401
    assert client.get("/api/problems").status_code == 401
    assert client.get("/api/logs").status_code == 401


def test_a_station_that_goes_away_is_502_everywhere(client, station):
    client.post("/api/login", json={"username": "cheng", "password": PASSWORD})
    station.stop()
    for path in ("/api/playlists", "/api/problems", "/api/logs"):
        r = client.get(path)
        assert r.status_code == 502, path
        assert r.json()["error"] == "station_unreachable"


def test_the_station_own_errors_are_passed_through(client, station):
    client.post("/api/login", json={"username": "cheng", "password": PASSWORD})
    r = client.get("/api/logs?level=NOPE&limit=5")
    assert r.status_code in (200, 400)


def test_the_query_reaches_the_station(client, station):
    seen: list[str] = []
    station.on_request(lambda headers, path: seen.append(path))
    client.post("/api/login", json={"username": "cheng", "password": PASSWORD})
    assert client.get("/api/logs?level=WARN&limit=7").status_code == 200
    # the filters travelled with the call
    assert any(p.startswith("/logs") and "level=WARN" in p and "limit=7" in p for p in seen), seen


def test_create_and_conflict_pass_through(client, station):
    client.post("/api/login", json={"username": "cheng", "password": PASSWORD})
    r = client.post("/api/playlists", json={"name": "ost", "order": "sorted", "entries": []})
    assert r.status_code == 201
    r = client.post("/api/playlists", json={"name": "ost", "order": "sorted", "entries": []})
    assert r.status_code == 409
    assert r.json()["error"] == "exists"
    assert r.json()["message"] == "a playlist of that name exists"


def test_edit_and_delete_pass_through(client, station):
    client.post("/api/login", json={"username": "cheng", "password": PASSWORD})
    client.post("/api/playlists", json={"name": "gone", "entries": []})
    r = client.put("/api/playlists/gone", json={"order": "shuffle", "entries": []})
    assert r.status_code == 200 and r.json()["order"] == "shuffle"
    assert client.delete("/api/playlists/gone").status_code == 204
    assert client.delete("/api/playlists/gone").status_code == 404


def test_skip_passes_through(client, station):
    client.post("/api/login", json={"username": "cheng", "password": PASSWORD})
    client.post("/api/playlists", json={"name": "s", "entries": []})
    assert client.post("/api/playlists/s/skip").status_code == 204


def test_library_values_pass_through(client, station):
    client.post("/api/login", json={"username": "cheng", "password": PASSWORD})
    r = client.get("/api/library/genres")
    assert r.status_code == 200


def test_one_playlist_passes_through(client, station):
    client.post("/api/login", json={"username": "cheng", "password": PASSWORD})
    client.post("/api/playlists", json={"name": "one", "entries": []})
    r = client.get("/api/playlists/one")
    assert r.status_code == 200 and r.json()["name"] == "one"
    assert client.get("/api/playlists/none").status_code == 404


def test_a_track_is_deleted_by_ref_in_the_body(client, station):
    client.post("/api/login", json={"username": "cheng", "password": PASSWORD})
    station.set_library({}, [{"ref": "/lib/a.flac", "title": "A", "artist": None, "album": None, "genre": None, "track_no": None}])
    r = client.request("DELETE", "/api/library/tracks", json={"ref": "/lib/a.flac"})
    assert r.status_code == 200
    assert r.json()["id"]


def test_an_unknown_ref_is_404_from_the_station(client, station):
    client.post("/api/login", json={"username": "cheng", "password": PASSWORD})
    r = client.request("DELETE", "/api/library/tracks", json={"ref": "/no/such.flac"})
    assert r.status_code == 404


def test_roots_pass_through(client, station):
    client.post("/api/login", json={"username": "cheng", "password": PASSWORD})
    assert client.get("/api/library/roots").json() == {"roots": []}
    r = client.put("/api/library/roots", json={"roots": ["/no/such/dir"]})
    assert r.status_code in (200, 400)


def test_trash_and_audit_pass_through(client, station):
    client.post("/api/login", json={"username": "cheng", "password": PASSWORD})
    station.set_trash([{"id": "abc", "ref": "/lib/a.flac", "at": 1798000000}])
    assert client.get("/api/trash").json()[0]["id"] == "abc"
    assert client.post("/api/trash/abc/restore").status_code == 204
    assert client.post("/api/trash/empty").status_code == 204
    assert client.get("/api/audit").status_code == 200


def test_a_station_that_answers_something_that_is_not_json_is_one_clear_answer(client, station):
    """A proxy's error page, a half-written response: the browser gets a
    clear answer, not a 500 and a stack trace in the console's log."""
    import threading
    from http.server import BaseHTTPRequestHandler, HTTPServer

    class Garbage(BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(502)
            self.send_header("Content-Type", "text/html")
            self.end_headers()
            self.wfile.write(b"<html>bad gateway</html>")

        def log_message(self, *_a):
            pass

    srv = HTTPServer(("127.0.0.1", 0), Garbage)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    client.post("/api/login", json={"username": "cheng", "password": PASSWORD})
    # signed in; now the station the console calls turns into the garbage server
    client.app.state.station.base_url = f"http://127.0.0.1:{srv.server_port}"
    try:
        r = client.get("/api/playlists")
    finally:
        srv.shutdown()
    assert r.status_code == 502, r.status_code
    assert r.json()["error"] == "station_unreachable"
