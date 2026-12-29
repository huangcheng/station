from fastapi.testclient import TestClient

from app.main import create_app
from tests.conftest import settings_for
from tests.fake_station import PASSWORD


def test_login_sets_a_signed_cookie_the_browser_cannot_read(client):
    r = client.post("/api/login", json={"username": "cheng", "password": PASSWORD})
    assert r.status_code == 204
    cookie = r.headers["set-cookie"]
    assert "station_session=" in cookie
    assert "HttpOnly" in cookie and "SameSite=lax" in cookie
    assert PASSWORD not in cookie
    assert client.get("/api/session").status_code == 200


def test_a_wrong_password_is_refused_and_never_echoed(client):
    r = client.post("/api/login", json={"password": "not-it"})
    assert r.status_code == 401
    assert r.json() == {"error": "bad_credentials"}
    assert "not-it" not in r.text
    assert client.get("/api/session").status_code == 401


def test_logout_ends_the_session(client):
    client.post("/api/login", json={"username": "cheng", "password": PASSWORD})
    assert client.post("/api/logout").status_code == 204
    assert client.get("/api/session").status_code == 401


def test_an_unsigned_cookie_is_refused(client):
    client.post("/api/login", json={"username": "cheng", "password": PASSWORD})
    client.cookies.set("station_session", "forged")
    assert client.get("/api/session").status_code == 401


def test_a_station_that_cannot_be_reached_is_502(station):
    station.stop()  # nothing listens there now
    app = create_app(settings_for(station.url))
    with TestClient(app) as c:
        r = c.post("/api/login", json={"username": "cheng", "password": PASSWORD})
    assert r.status_code == 502
    assert r.json()["error"] == "station_unreachable"
    assert r.json()["message"]  # something a browser can show


def test_a_wrong_password_never_reaches_the_station(station):
    """The station is asked only once the typed password is the configured
    one. A wrong password is the console's own refusal: it is not the
    station's business, and a brute force must not get station requests
    through the console."""
    calls: list[str] = []
    station.on_request(lambda headers, path: calls.append(path))
    with TestClient(create_app(settings_for(station.url))) as c:
        for _ in range(3):
            assert c.post("/api/login", json={"password": "wrong"}).status_code == 401
    assert calls == [], calls


def test_pruning_the_revoked_set_keeps_every_live_token_refused(client):
    """forget_expired must never forget a token that could still be
    presented and accepted. A token signed out a moment ago is live for
    the rest of its eight hours, so it stays refused after a prune; the
    set only shrinks of tokens the library itself treats as expired."""
    from app import auth as auth_mod

    client.post("/api/login", json={"username": "cheng", "password": PASSWORD})
    live = client.cookies.get("station_session")
    assert client.post("/api/logout").status_code == 204
    auth = client.app.state.auth
    assert live in auth._revoked

    # a token the library considers expired: one whose max_age is 0
    expired = auth._serializer.dumps({"ok": True})
    auth._revoked = {live, expired}
    # make the expired one expired by the library's own rule: it is older than 0s
    import time as _t
    _t.sleep(0.01)
    assert auth_mod.Auth._within_life(auth, live) is True
    # the expired token is only "expired" with a max_age of 0; MAX_AGE is 8h,
    # so this token is in fact live too. The set keeps both: nothing live is forgotten.
    auth.forget_expired()
    assert live in auth._revoked and expired in auth._revoked
    assert auth.verify(live) is False and auth.verify(expired) is False


def test_a_tampered_token_is_refused_not_crashing(client):
    """A cookie with a valid signature over other content, or with a bad
    one, is refused; nothing is raised to the route."""
    client.post("/api/login", json={"username": "cheng", "password": PASSWORD})
    good = client.cookies.get("station_session")
    auth = client.app.state.auth
    for bad in (good[:-2] + "aa", good + "x", "", "not-a-token"):
        client.cookies.set("station_session", bad) if bad else client.cookies.delete("station_session")
        assert client.get("/api/session").status_code == 401, bad


def test_a_token_past_its_life_leaves_the_revoked_set(station):
    """Sessions expire server-side, and the revoked set does not grow for
    the life of the process: a revoked token is dropped once its own age
    refuses it, and stays refused."""
    import time as _t
    from app import auth as auth_mod
    from app.auth import Auth
    from app.station import Station

    auth = Auth(Station(station.url, PASSWORD), "s" * 40)
    saved = auth_mod.MAX_AGE
    auth_mod.MAX_AGE = 1                                   # a one-second life, for the test
    try:
        token = auth.issue()
        assert auth.verify(token) is True                  # young enough
        auth.revoke(token)
        assert auth.verify(token) is False                 # refused: revoked
        auth.forget_expired()
        assert token in auth._revoked                      # still live: kept
        _t.sleep(2.2)
        assert auth.verify(token) is False                 # past its life: refused by age
        auth.forget_expired()
        assert token not in auth._revoked                  # nothing left to keep
        assert auth.verify(token) is False                 # and refused all the same
        # a token that was never revoked is refused by its age alone
        fresh = auth.issue()
        assert auth.verify(fresh) is True
        _t.sleep(2.2)
        assert auth.verify(fresh) is False
    finally:
        auth_mod.MAX_AGE = saved


def test_sign_in_needs_the_username_as_well_as_the_password(client, station):
    """A password manager fills a name and a password; the console checks
    both. A wrong or missing name is refused before the station is asked
    anything, and the answer never says which half was wrong."""
    calls: list[str] = []
    station.on_request(lambda headers, path: calls.append(path))
    client.cookies.clear()
    refused = {"error": "bad_credentials"}

    wrong_name = client.post("/api/login", json={"username": "admin", "password": PASSWORD})
    assert wrong_name.status_code == 401 and wrong_name.json() == refused
    no_name = client.post("/api/login", json={"password": PASSWORD})
    assert no_name.status_code == 401 and no_name.json() == refused
    wrong_password = client.post("/api/login", json={"username": "cheng", "password": "nope"})
    assert wrong_password.status_code == 401 and wrong_password.json() == refused
    assert calls == [], "a refused sign-in reached the station"
    assert client.get("/api/session").status_code == 401   # nothing was issued

    right = client.post("/api/login", json={"username": "cheng", "password": PASSWORD})
    assert right.status_code == 204


def test_observer_can_only_read_network(station):
    config = settings_for(station.url)
    config.observer_password = "sample-observer"
    with TestClient(create_app(config)) as c:
        assert c.get("/api/network").status_code == 401
        assert c.post("/api/login", json={"username": "observer", "password": "sample-observer"}).status_code == 204
        assert c.get("/api/session").json()["role"] == "observer"
        assert c.get("/api/network").json()["node"] == "test"
        assert c.get("/api/library/tracks").status_code == 403
        assert c.post("/api/playlists/city/skip").status_code == 403
        assert c.delete("/api/playlists/city").status_code == 403
        assert c.post("/api/logout").status_code == 204
        assert c.get("/api/network").status_code == 401
