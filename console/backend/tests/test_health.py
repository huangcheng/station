from fastapi.testclient import TestClient

from app.config import Settings
from app.main import create_app


def settings() -> Settings:
    """Settings by the names the environment uses, as production reads them."""
    return Settings.model_validate({
        "STATION_ADMIN_PASSWORD": "test",
        "SESSION_SECRET": "test-secret-test-secret",
    })


def test_health_needs_no_session():
    client = TestClient(create_app(settings()))
    r = client.get("/api/health")
    assert r.status_code == 200
    assert r.json() == {"status": "ok"}


def test_the_spa_catch_all_does_not_take_the_api_routes(tmp_path, monkeypatch):
    """With a built app to serve, /api/* still reaches its routes: the
    catch-all that serves the app's index is registered last."""
    dist = tmp_path / "dist"
    (dist / "assets").mkdir(parents=True)
    (dist / "index.html").write_text("<html><body>app</body></html>")
    monkeypatch.setenv("STATION_STATIC_DIR", str(dist))
    client = TestClient(create_app(settings()))
    assert client.get("/api/health").json() == {"status": "ok"}
    assert client.get("/api/session").status_code == 401
    assert client.get("/playlists/new").text == "<html><body>app</body></html>"
