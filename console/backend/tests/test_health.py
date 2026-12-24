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
