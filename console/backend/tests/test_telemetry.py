import logging

from app.config import Settings
from app.telemetry import configure


def test_without_an_endpoint_nothing_is_exported_and_nothing_is_logged(caplog):
    with caplog.at_level(logging.WARNING):
        configure(Settings.model_validate({"STATION_ADMIN_PASSWORD": "x", "SESSION_SECRET": "y"}))
    assert caplog.records == []


def test_with_an_endpoint_spans_reach_a_collector():
    import threading
    from http.server import BaseHTTPRequestHandler, HTTPServer
    from opentelemetry import trace

    received: list[bytes] = []

    class H(BaseHTTPRequestHandler):
        def do_POST(self):
            n = int(self.headers.get("Content-Length", "0"))
            received.append(self.rfile.read(n))
            self.send_response(200)
            self.end_headers()

        def log_message(self, *_a):
            pass

    srv = HTTPServer(("127.0.0.1", 0), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    provider = configure(Settings.model_validate(
        {"STATION_ADMIN_PASSWORD": "x", "SESSION_SECRET": "y",
         "OTEL_EXPORTER_OTLP_ENDPOINT": f"http://127.0.0.1:{srv.server_port}"}))
    # the provider configure returned, not the global: the global can be set only once
    with provider.get_tracer(__name__).start_as_current_span("shipped"):
        pass
    provider.force_flush()
    srv.shutdown()
    assert received, "no span reached the collector"


def test_the_station_call_is_a_child_of_the_request_span(span_keeper):
    """One trace: the console's request is the parent, its call to the
    station a child."""
    from opentelemetry import trace
    from app.main import create_app
    from tests.conftest import settings_for
    from tests.fake_station import FakeStation, PASSWORD
    from fastapi.testclient import TestClient

    fake = FakeStation()
    fake.start()
    try:
        with TestClient(create_app(settings_for(fake.url))) as c:
            c.post("/api/login", json={"username": "cheng", "password": PASSWORD})
            c.get("/api/playlists")
    finally:
        fake.stop()
    provider = trace.get_tracer_provider()
    provider.force_flush()
    spans = list(span_keeper.spans)
    listing = next((s for s in spans if s.name == "GET /api/playlists" and s.parent is None), None)
    assert listing is not None, [s.name for s in spans]
    in_trace = [s for s in spans if s.context.trace_id == listing.context.trace_id and s.name != listing.name]
    assert any(s.name == "GET" for s in in_trace), (
        f"the listing's trace holds only its own span: {[s.name for s in spans]}")


def test_under_a_real_async_server_the_station_call_is_a_child(span_keeper):
    """The way uvicorn runs it: an async loop, one request in flight.
    TestClient runs a request synchronously, which hid that the client
    span was not a child of the request's."""
    import anyio
    from opentelemetry import trace
    from app.main import create_app
    from tests.conftest import settings_for
    from tests.fake_station import FakeStation, PASSWORD
    import httpx

    fake = FakeStation()
    fake.start()
    try:
        app = create_app(settings_for(fake.url))

        async def go():
            async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://c") as c:
                await c.post("/api/login", json={"username": "cheng", "password": PASSWORD})
                r = await c.get("/api/playlists")
                assert r.status_code == 200

        anyio.run(go)
    finally:
        fake.stop()
    trace.get_tracer_provider().force_flush()
    spans = list(span_keeper.spans)
    listing = next((s for s in spans if s.name == "GET /api/playlists" and s.parent is None), None)
    assert listing is not None, [s.name for s in spans]
    in_trace = [s for s in spans if s.context.trace_id == listing.context.trace_id and s.name != listing.name]
    assert in_trace, f"the listing's trace holds only its own span: {[s.name for s in spans]}"


def test_under_uvicorn_the_station_call_is_a_child(span_keeper):
    """The deployed shape: uvicorn on a socket. In-process transports
    share the request's task; a real server may not."""
    import httpx, anyio, socket, threading, time
    from opentelemetry import trace
    import uvicorn
    from app.main import create_app
    from tests.conftest import settings_for
    from tests.fake_station import FakeStation, PASSWORD

    fake = FakeStation()
    fake.start()
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0)); port = s.getsockname()[1]
    app = create_app(settings_for(fake.url))
    server = uvicorn.Server(uvicorn.Config(app, host="127.0.0.1", port=port, log_level="error"))
    thread = threading.Thread(target=server.run, daemon=True); thread.start()
    for _ in range(50):
        try:
            socket.create_connection(("127.0.0.1", port), timeout=0.2).close(); break
        except OSError:
            time.sleep(0.1)
    try:
        with httpx.Client(base_url=f"http://127.0.0.1:{port}") as c:
            c.post("/api/login", json={"username": "cheng", "password": PASSWORD})
            assert c.get("/api/playlists").status_code == 200
    finally:
        server.should_exit = True
        thread.join(timeout=5)
        fake.stop()
    trace.get_tracer_provider().force_flush()
    spans = list(span_keeper.spans)
    listing = next((s for s in spans if s.name == "GET /api/playlists" and s.parent is None), None)
    assert listing is not None, [s.name for s in spans]
    in_trace = [s for s in spans if s.context.trace_id == listing.context.trace_id and s.name != listing.name]
    assert in_trace, f"under uvicorn, the listing's trace holds only its own span: {[s.name for s in spans]}"
