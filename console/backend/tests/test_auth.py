from fastapi.testclient import TestClient

from app.main import create_app
from tests.conftest import settings_for
from tests.fake_station import PASSWORD


def test_login_sets_a_signed_cookie_the_browser_cannot_read(client):
    r = client.post("/api/login", json={"password": PASSWORD})
    assert r.status_code == 204
    cookie = r.headers["set-cookie"]
    assert "station_session=" in cookie
    assert "HttpOnly" in cookie and "SameSite=lax" in cookie
    assert PASSWORD not in cookie
    assert client.get("/api/session").status_code == 200


def test_a_wrong_password_is_refused_and_never_echoed(client):
    r = client.post("/api/login", json={"password": "not-it"})
    assert r.status_code == 401
    assert r.json() == {"error": "bad_password"}
    assert "not-it" not in r.text
    assert client.get("/api/session").status_code == 401


def test_logout_ends_the_session(client):
    client.post("/api/login", json={"password": PASSWORD})
    assert client.post("/api/logout").status_code == 204
    assert client.get("/api/session").status_code == 401


def test_an_unsigned_cookie_is_refused(client):
    client.post("/api/login", json={"password": PASSWORD})
    client.cookies.set("station_session", "forged")
    assert client.get("/api/session").status_code == 401


def test_a_station_that_cannot_be_reached_is_502(station):
    station.stop()  # nothing listens there now
    app = create_app(settings_for(station.url))
    with TestClient(app) as c:
        r = c.post("/api/login", json={"password": PASSWORD})
    assert r.status_code == 502
    assert r.json()["error"] == "station_unreachable"
    assert r.json()["message"]  # something a browser can show
