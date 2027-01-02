"""Release checks against generated observations and test-owned HTTP services."""
import datetime as dt
import json

import httpx
from fastapi.testclient import TestClient

from app import monitor, program, routing
from app.main import create_app
from app.state import State
from tests.conftest import settings_for
from tests.test_operations import login


def test_recovery_accounts_for_the_whole_owner_and_excludes_unhealthy_mounts():
    rule = dict(primary="/main", standby="/reserve", live="/live", starts=10, ends=20)
    sources = [dict(mount=m, owner="a", hidden=False) for m in ("/main", "/reserve", "/live")]
    network = dict(mounts=sources)
    assert routing.recovery(rule, "/live", network, set(), 15)["target"] is None
    sources[1]["owner"] = "b"
    assert routing.recovery(rule, "/live", network, set(), 15) == {
        "owner": "a", "target": "/reserve", "reason": "Standby"}
    assert routing.recovery(rule, "/main", network, {"/reserve"}, 20)["target"] is None
    assert routing.choose(rule, network, set(), 15) == ("/live", "Live")
    assert routing.recovery(rule, None, network, set(), 15) is None


def test_listener_hours_count_only_known_adjacent_observations():
    rows = [dict(at=at, listeners=count, node=node) for at, count, node in [
        (0, 0, "a"), (30, 0, "a"), (65, 4, "a"), (95, None, "a"), (125, 50, "a"),
        (185, 50, "a"), (215, 50, "b"), (245, 30, "b")]]
    assert monitor.audience(rows) == {"seconds": 95, "listener_hours": 1270 / 3600}
    assert monitor.audience(rows[:1])["listener_hours"] is None
    assert monitor.audience(rows[:2])["listener_hours"] == 0


def schedule():
    return dict(playlist="city", timezone="UTC", daily=[
        dict(start="06:00", order="shuffle", entries=[{"type": "genre", "value": "Morning"}]),
        dict(start="23:00", order="sorted", entries=[{"type": "genre", "value": "Evening"}])])


def test_preview_tracks_midnight_overrides_and_clock_changes():
    draft = schedule()
    draft["weekly"] = {"tue": [dict(draft["daily"][0], start="07:00")]}
    now = dt.datetime(2027, 1, 5, 1, tzinfo=dt.timezone.utc)
    assert [(at.hour, slot["start"]) for at, slot in program.timeline(draft, now)] == [
        (1, "23:00"), (7, "07:00")]
    draft["timezone"] = "America/New_York"
    draft["daily"][0]["start"] = "01:30"
    now = dt.datetime(2026, 11, 1, 5, 15, tzinfo=dt.timezone.utc)
    windows = list(program.timeline(draft, now))
    assert [s["start"] for _, s in windows[:4]] == ["23:00", "01:30", "23:00", "01:30"]
    assert windows[1][0].utcoffset() != windows[3][0].utcoffset()
    assert all(program.current(draft, at)[1] == slot["start"] for at, slot in windows)


def test_guide_omits_missing_hour_and_uses_remaining_occurrence_of_repeated_hour():
    draft = dict(schedule(), timezone="America/New_York")
    draft["daily"][0]["start"] = "02:30"
    spring = dt.datetime(2026, 3, 8, 6, tzinfo=dt.timezone.utc)
    assert "at" not in program.guide(draft, spring)["programs"][0]
    draft["daily"][0]["start"] = "01:30"
    fall = dt.datetime(2026, 11, 1, 5, 45, tzinfo=dt.timezone.utc)
    assert program.guide(draft, fall)["programs"][0]["at"] == (fall + dt.timedelta(minutes=45)).timestamp()


def test_preview_resolves_the_draft_without_saving_or_changing_playout(client):
    draft = schedule()
    assert client.post("/api/schedule/preview", json=draft).status_code == 401
    login(client)
    calls = []

    def station(request):
        if request.method == "GET" and request.url.path == "/playlists/city":
            return httpx.Response(200, json={"order": "sorted"})
        assert (request.method, request.url.path) == ("POST", "/playlists/preview")
        calls.append(json.loads(request.content))
        return httpx.Response(200, json={"tracks": 0 if calls[-1]["order"] == "shuffle" else 3})

    client.app.state.station._http = httpx.AsyncClient(transport=httpx.MockTransport(station))
    result = client.post("/api/schedule/preview", json=draft).raise_for_status().json()
    assert {w["tracks"] for w in result["windows"]} == {0, 3}
    assert {c["order"] for c in calls} == {"sorted", "shuffle"}
    assert all(c["entries"] == next(s["entries"] for s in draft["daily"] if s["order"] == c["order"])
               for c in calls)
    assert client.get("/api/schedule").json()["schedule"] is None
    assert client.post("/api/schedule/preview", json=dict(draft, timezone="Missing/Zone")).status_code == 422


def test_account_change_only_invalidates_that_users_session(station, tmp_path):
    config = settings_for(station.url)
    config.database = str(tmp_path / "session")
    config.accounts = [dict(username="day", password="test-login", role="dj", mounts=["/city"])]
    with TestClient(create_app(config)) as client:
        auth = client.app.state.auth
        operator, dj = auth.issue(), auth.issue("dj", "day")
        assert auth.verify(operator) and auth.verify(dj)
    config.accounts[0]["mounts"] = ["/other"]
    with TestClient(create_app(config)) as client:
        auth = client.app.state.auth
        assert auth.verify(operator) and not auth.verify(dj)
        assert auth.verify(auth.issue("dj", "day"))
    config.accounts[0]["mounts"] = ["/city"]
    with TestClient(create_app(config)) as client:
        auth = client.app.state.auth
        assert auth.verify(operator) and not auth.verify(dj)
        restored = auth.issue("dj", "day")
    accounts, config.accounts = config.accounts, []
    with TestClient(create_app(config)) as client:
        assert not client.app.state.auth.verify(restored)
    config.accounts = accounts
    with TestClient(create_app(config)) as client:
        auth = client.app.state.auth
        assert auth.verify(operator) and not auth.verify(restored)
        assert auth.verify(auth.issue("dj", "day"))


def test_console_access_across_registered_operator_routes(station):
    config = settings_for(station.url)
    config.observer_password = "test-observer"
    config.accounts = [dict(username="day", password="test-login", role="dj", mounts=["/city"])]
    public = {"health", "session", "login", "logout", "availability", "channels",
              "regions/{name}", "tune/{name}", "artwork/{name}", "radio/{name}"}
    with TestClient(create_app(config)) as c:
        for user, role in [(None, None), ("observer", "observer"), ("day", "dj")]:
            if role:
                c.cookies.set("station_session", c.app.state.auth.issue(role, user))
            checked = set()
            for path, methods in c.app.openapi()["paths"].items():
                if path.startswith("/api/edge/") or path.removeprefix("/api/") in public:
                    continue
                url = path.format(name="other", member_id=1, action="approve", id="1", what="genres")
                for method in methods:
                    response = c.request(method, url, json={})
                    allowed = (method == "get" and
                               (role == "observer" and url in ("/api/network", "/api/network/history")
                                or role == "dj" and url == "/api/dj"))
                    expected = 200 if allowed else (403 if role else 401)
                    assert response.status_code == expected, (role, method, url, response.text)
                    checked.add((method, url))
            assert ("post", "/api/schedule/preview") in checked and len(checked) >= 30


def test_audit_is_bounded_across_restart(tmp_path):
    db = tmp_path / "audit"
    state = State(str(db))
    with state.transaction() as conn:
        conn.executemany("INSERT INTO changes(at,actor,operation,status) VALUES (?, 'tester','POST',204)",
                         ((i,) for i in range(10000)))
    state.record("operator", "PUT /api/schedule", 200)
    state.db.close()
    state = State(str(db))
    assert state.db.execute("SELECT count(*),min(id) FROM changes").fetchone()[:] == (10000, 2)
    assert len(state.changes()) == 100 and state.changes()[0]["actor"] == "operator"
    state.db.close()
