import datetime as dt
import io
import time
import wave

from fastapi.testclient import TestClient
import pyotp
import pytest

from app.main import create_app
from app.program import current
from app.state import State
from tests.conftest import settings_for
from tests.fake_station import PASSWORD


def login(client):
    assert client.post("/api/login", json={"username": "cheng", "password": PASSWORD}).status_code == 204


def test_dj_scope_second_factor_revocation_and_audit(station, tmp_path):
    config = settings_for(station.url)
    config.database = str(tmp_path / "test.db")
    secret = pyotp.random_base32()
    config.accounts = [dict(username="evening", password="example", role="dj", mounts=["/city"], totp=secret)]
    station.set_playlists([{"mount": "/city", "status": "playing", "now": {"title": "Test", "ref": "private"}},
                           {"mount": "/other", "status": "playing"}])
    credentials = {"username": "evening", "password": "example"}
    with TestClient(create_app(config)) as c:
        assert c.post("/api/login", json=credentials).status_code == 401
        credentials["code"] = pyotp.TOTP(secret).now()
        assert c.post("/api/login", json=credentials).status_code == 204
        assert c.post("/api/login", json=credentials).status_code == 401
        assert c.get("/api/dj").json() == [{"mount": "/city", "title": "Test", "status": "playing"}]
        assert c.post("/api/playlists/city/skip").status_code == 204
        assert c.post("/api/playlists/other/skip").status_code == 403
        assert c.delete("/api/playlists/city").status_code == 403
        for path in ["changes", "playlists", "imports", "schedule", "network/history"]:
            assert c.get("/api/" + path).status_code == 403
        token = c.cookies.get("station_session")
        assert c.post("/api/logout").status_code == 204
    with TestClient(create_app(config)) as c:
        c.cookies.set("station_session", token)
        assert c.get("/api/session").status_code == 401
        c.cookies.clear()
        login(c)
        rows = c.get("/api/changes").json()
        assert any(r["actor"] == "evening" and r["operation"] == "POST /api/playlists/city/skip"
                   and r["status"] == 204 for r in rows)
        assert "example" not in str(rows) and secret not in str(rows)
        active = c.cookies.get("station_session")
    config.username = "replacement"
    with TestClient(create_app(config)) as c:
        c.cookies.set("station_session", active)
        assert c.get("/api/session").status_code == 401


def test_import_only_publishes_complete_unique_audio(station, tmp_path):
    config = settings_for(station.url)
    config.import_dir = str(tmp_path)
    stream = io.BytesIO()
    with wave.open(stream, "wb") as audio:
        audio.setparams((1, 2, 8000, 0, "NONE", ""))
        audio.writeframes(b"\x00\x01" * 800)
    data = stream.getvalue()
    with TestClient(create_app(config)) as c:
        def upload(body):
            return c.post("/api/imports", content=body, headers={"Content-Type": "audio/wav"})
        assert upload(data).status_code == 401
        login(c)
        assert c.get("/api/imports").json()["available"] > 0
        assert upload(data[:-40]).status_code == 422
        assert not list(tmp_path.iterdir())
        assert upload(data).status_code == 201
        assert upload(data).status_code == 409
        assert [p.read_bytes() for p in tmp_path.iterdir()] == [data]


def test_weekly_rollover_dst_and_public_fields(station, tmp_path):
    config = settings_for(station.url)
    config.database = str(tmp_path / "db")
    slot = {"start": "06:00", "label": "Day", "entries": [{"type": "folder", "value": "/private"}]}
    late = {**slot, "start": "22:00", "label": "Late"}
    schedule = {"enabled": True, "public": True, "playlist": "city", "timezone": "America/New_York",
                "daily": [slot], "weekly": {"sat": [late]}}
    for hour in (5, 6):
        assert current(schedule, dt.datetime(2026, 11, 1, hour, 30, tzinfo=dt.timezone.utc))[1] == "22:00"
    with TestClient(create_app(config)) as c:
        assert c.put("/api/schedule", json=schedule).status_code == 401
        login(c)
        assert c.put("/api/schedule", json={**schedule, "daily": []}).status_code == 422
        assert c.put("/api/schedule", json=schedule).status_code == 200
        c.cookies.clear()
        assert c.get("/api/radio/other").json()["programs"] == []
        guide = c.get("/api/radio/city").json()
        assert guide["programs"] and "/private" not in str(guide) and "entries" not in str(guide)


def test_history_retains_unknown_and_zero(tmp_path):
    path = str(tmp_path / "db")
    store = State(path)
    now = int(time.time())
    store.sample({"node": "old"}, now-90000)
    store.sample({"node": "a", "mounts": [{"listeners": 0}]}, now-2)
    store.sample({"node": "a", "mounts": [{"listeners": None}]}, now-1)
    store.sample({}, now)
    store.db.close()
    store = State(path)
    assert [r["listeners"] for r in store.history()] == [None, None, 0]
    assert store.db.execute("SELECT count(*) FROM samples").fetchone()[0] == 3
    store.db.close()


@pytest.mark.asyncio
async def test_schedule_reconciles_once_and_preserves_audio_on_empty_preview(tmp_path):
    from types import SimpleNamespace

    import httpx

    from app.operations import reconcile
    from app.station import Station

    now = dt.datetime.now(dt.timezone.utc)
    slot = {"start": "00:00", "entries": [{"type": "genre", "value": "Ambient"}]}
    schedule = {"playlist": "city", "timezone": "UTC", "daily": [slot], "public": True}
    live = {"entries": [], "order": "shuffle", "status": "playing", "now": {"title": "Local test"}}
    tracks = 0
    writes = []

    def respond(request):
        import json
        if request.method == "GET":
            assert request.url.path == "/playlists/city"
            return httpx.Response(200, json=live)
        if request.method == "POST":
            assert request.url.path == "/playlists/preview"
            assert json.loads(request.content)["entries"] == slot["entries"]
            return httpx.Response(200, json={"tracks": tracks})
        assert request.method == "PUT" and request.url.path == "/playlists/city"
        writes.append(json.loads(request.content))
        live.update(writes[-1])
        return httpx.Response(200, json=live)

    path = str(tmp_path / "schedule.db")
    async with httpx.AsyncClient(transport=httpx.MockTransport(respond)) as http:
        state = SimpleNamespace(store=State(path), station=Station("http://localhost", PASSWORD, http))
        state.store.save(schedule)
        assert "Empty" in await reconcile(state, schedule, now)
        assert not writes
        tracks = 2
        await reconcile(state, schedule, now)
        state.store.db.close()
        state.store = State(path)
        await reconcile(state, state.store.schedule(), now)
        assert writes == [{"name": "city", "order": "shuffle", "entries": slot["entries"]}]
        assert state.store.changes()[0]["actor"] == "scheduler"
        assert state.store.recent("city") == [{"at": int(now.timestamp()), "title": "Local test"}]
        state.store.db.close()


def test_backup_and_restore_use_fresh_paths(tmp_path):
    from pathlib import Path
    import runpy

    copy = runpy.run_path(str(Path(__file__).resolve().parents[3] / "scripts/console-backup.py"))["copy"]
    original, backup, restored = [tmp_path / f"{name}.db" for name in ("source", "backup", "restored")]
    source = State(original)
    source.record("test", "PUT /playlists/city", 200)
    copy(original, backup)
    source.record("after", "POST /api/playlists", 201)
    with pytest.raises(FileExistsError):
        copy(original, backup)
    copy(backup, restored)
    recovered = State(restored)
    assert [row["actor"] for row in recovered.changes()] == ["test"]
    assert len(source.changes()) == 2
    recovered.db.close()
    source.db.close()
