import pytest
from fastapi.testclient import TestClient
from opentelemetry import trace
from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.sdk.trace.export import SimpleSpanProcessor, SpanExporter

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
        "CONSOLE_USERNAME": "cheng",
    })


@pytest.fixture
def client(station):
    app = create_app(settings_for(station.url))
    with TestClient(app) as c:
        yield c


# ---------------------------------------------------------------- telemetry
# OpenTelemetry's global tracer provider can be set once per process, and
# the first code to set it wins. The tests set it here, at import, before
# any test can: a provider they can read. Every app the tests build then
# reports through it, and the FastAPI and httpx instrumentation, which
# read the global, are covered too.


class _Keep(SpanExporter):
    """Every span the process creates, for the tests that look at them."""

    def __init__(self):
        self.spans: list = []

    def export(self, batch):
        self.spans.extend(batch)
        return True


KEEPER = _Keep()
_PROVIDER = TracerProvider()
_PROVIDER.add_span_processor(SimpleSpanProcessor(KEEPER))
trace.set_tracer_provider(_PROVIDER)


@pytest.fixture(scope="session")
def span_keeper() -> _Keep:
    return KEEPER
