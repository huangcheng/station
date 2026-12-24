import pytest
from fastapi.testclient import TestClient

from app.config import Settings
from app.main import create_app
from tests.fake_station import PASSWORD, FakeStation


@pytest.fixture
def station():
    fake = FakeStation()
    fake.start()
    yield fake
    fake.stop()


def settings_for(station_url: str) -> Settings:
    return Settings.model_validate({
        "STATION_URL": station_url,
        "STATION_ADMIN_PASSWORD": PASSWORD,
        "SESSION_SECRET": "test-secret-test-secret-test-secret",
    })


@pytest.fixture
def client(station):
    app = create_app(settings_for(station.url))
    with TestClient(app) as c:
        yield c
