"""A stand-in for the station's API: the same routes, over real HTTP.

The console's tests talk to it with httpx as they talk to the station,
so what they prove is the wire behaviour, not a mocked client.
"""

from __future__ import annotations

import json
import threading
from collections.abc import Callable
from http.server import BaseHTTPRequestHandler, HTTPServer

PASSWORD = "hackme"


class _Handler(BaseHTTPRequestHandler):
    playlists: list[dict] = []
    problems: list[dict] = []
    logs: list[dict] = []
    on_request: Callable | None = None  # a test's hook: (headers, path with query)

    def _reply(self, status: int, body=None):
        data = json.dumps(body if body is not None else {}).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _authorized(self) -> bool:
        return self.headers.get("Authorization") == f"Bearer {PASSWORD}"

    def do_GET(self):
        if _Handler.on_request is not None:
            _Handler.on_request(self.headers, self.path)
        if not self._authorized():
            return self._reply(401, {"error": "unauthorized", "message": "no token"})
        if self.path == "/playlists":
            return self._reply(200, _Handler.playlists)
        if self.path == "/library/roots":
            return self._reply(200, {"roots": []})
        if self.path.startswith("/library/problems"):
            return self._reply(200, _Handler.problems)
        if self.path.startswith("/logs"):
            return self._reply(200, _Handler.logs)
        return self._reply(404, {"error": "not_found", "message": "no such route"})

    def log_message(self, *_args):
        pass


class FakeStation:
    """Runs on a free loopback port. `url` is its base URL."""

    def __init__(self):
        self._server = HTTPServer(("127.0.0.1", 0), _Handler)
        self.url = f"http://127.0.0.1:{self._server.server_port}"
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)

    def start(self):
        _Handler.playlists = []
        _Handler.on_request = None
        self._thread.start()

    def stop(self):
        self._server.shutdown()

    def on_request(self, hook: Callable):
        """Call `hook(headers, path)` for every request the fake receives."""
        _Handler.on_request = hook

    def set_playlists(self, playlists: list[dict]):
        _Handler.playlists = playlists
