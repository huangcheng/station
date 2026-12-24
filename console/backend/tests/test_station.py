import httpx
import pytest

pytestmark = pytest.mark.asyncio
from app.station import Station
from tests.fake_station import PASSWORD


async def test_every_call_carries_the_token(station):
    async with httpx.AsyncClient() as http:
        s = Station(station.url, PASSWORD, http=http)
        r = await s.get("/playlists")
    assert r.status_code == 200


async def test_an_unreachable_station_is_one_error_not_a_stack_trace():
    async with httpx.AsyncClient() as http:
        s = Station("http://127.0.0.1:9", PASSWORD, http=http)  # nothing on port 9
        with pytest.raises(httpx.ConnectError):
            await s.get("/playlists")


def test_a_trace_reaches_the_station(station):
    """The trace context travels: the station's handler sees a traceparent."""
    seen: list[str | None] = []
    station.on_request(lambda headers, _path: seen.append(headers.get("traceparent")))
    from opentelemetry import trace
    from opentelemetry.sdk.trace import TracerProvider
    trace.set_tracer_provider(TracerProvider())

    async def go():
        async with httpx.AsyncClient() as http:
            s = Station(station.url, PASSWORD, http=http)
            with trace.get_tracer(__name__).start_as_current_span("console request"):
                await s.get("/playlists")

    import anyio
    anyio.run(go)
    assert seen and seen[0] and seen[0].startswith("00-")
