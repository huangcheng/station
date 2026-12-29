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
    values: dict[str, list[str]] = {}
    roots: list[str] = []
    trash: list[dict] = []
    audit: list[dict] = []
    tracks: list[dict] = []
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

    def _body(self) -> dict:
        n = int(self.headers.get("Content-Length", "0"))
        return json.loads(self.rfile.read(n) or b"{}")

    def do_POST(self):
        if not self._authorized():
            return self._reply(401, {"error": "unauthorized", "message": "no token"})
        if self.path == "/playlists":
            body = self._body()
            if any(p["name"] == body["name"] for p in _Handler.playlists):
                return self._reply(409, {"error": "exists", "message": "a playlist of that name exists"})
            row = {"name": body["name"], "mount": "/" + body["name"], "order": body.get("order", "sorted"),
                   "entries": body.get("entries", []), "tracks": 0, "status": "empty", "listeners": 0, "now": None}
            _Handler.playlists.append(row)
            return self._reply(201, row)
        if self.path.endswith("/skip"):
            return self._reply(204)
        if self.path == "/trash/empty":
            _Handler.trash = []
            return self._reply(204)
        if self.path.endswith("/restore"):
            _Handler.trash = [t for t in _Handler.trash if t["id"] != self.path.split("/")[-2]]
            return self._reply(204)
        return self._reply(404, {"error": "not_found", "message": "no such route"})

    def do_DELETE(self):
        if not self._authorized():
            return self._reply(401, {"error": "unauthorized", "message": "no token"})
        if self.path.startswith("/library/tracks/"):
            from urllib.parse import unquote
            ref = unquote(self.path[len("/library/tracks/"):])
            if not any(t["ref"] == ref for t in _Handler.tracks):
                return self._reply(404, {"error": "not_found", "message": "no such track"})
            _Handler.tracks = [t for t in _Handler.tracks if t["ref"] != ref]
            return self._reply(200, {"id": "abc123", "path": f"/trash/abc123-{ref.rsplit('/', 1)[-1]}"})
        name = self.path.rstrip("/").rsplit("/", 1)[-1]
        before = len(_Handler.playlists)
        _Handler.playlists = [p for p in _Handler.playlists if p["name"] != name]
        return self._reply(204 if len(_Handler.playlists) < before else 404)

    def do_PUT(self):
        if not self._authorized():
            return self._reply(401, {"error": "unauthorized", "message": "no token"})
        if self.path == "/network/membership":
            change = self._body()
            self.server.membership_changes.append(change)
            return self._reply(self.server.membership_status, change)
        if self.path == "/library/roots":
            import os
            body = self._body()
            bad = [r for r in body["roots"] if not os.path.isdir(r)]
            if bad:
                return self._reply(400, {"error": "invalid_root", "message": bad[0]})
            _Handler.roots = body["roots"]
            return self._reply(200, {"roots": _Handler.roots})
        name = self.path.rstrip("/").rsplit("/", 1)[-1]
        row = next((p for p in _Handler.playlists if p["name"] == name), None)
        if row is None:
            return self._reply(404, {"error": "not_found", "message": "no such playlist"})
        body = self._body()
        row["order"] = body.get("order", row["order"])
        row["entries"] = body.get("entries", row["entries"])
        return self._reply(200, row)

    def do_GET(self):
        if _Handler.on_request is not None:
            _Handler.on_request(self.headers, self.path)
        if not self._authorized():
            return self._reply(401, {"error": "unauthorized", "message": "no token"})
        if self.path == "/network":
            return self._reply(self.server.network_status, self.server.network)
        if self.path == "/playlists":
            return self._reply(200, _Handler.playlists)
        if self.path.startswith("/playlists/"):
            name = self.path.rsplit("/", 1)[-1]
            row = next((p for p in _Handler.playlists if p["name"] == name), None)
            if row is None:
                return self._reply(404, {"error": "not_found", "message": "no such playlist"})
            return self._reply(200, row)
        if self.path == "/library/roots":
            return self._reply(200, {"roots": _Handler.roots})
        if self.path in ("/library/artists", "/library/albums", "/library/genres"):
            return self._reply(200, _Handler.values.get(self.path.rsplit("/", 1)[-1], []))
        if self.path == "/library/tracks":
            return self._reply(200, _Handler.tracks)
        if self.path == "/trash":
            return self._reply(200, _Handler.trash)
        if self.path == "/audit":
            return self._reply(200, _Handler.audit)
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
        self._server.network = self.network = {"node": "test", "peers": [], "mounts": [], "memory_bytes": 128}
        self._server.membership_changes = self.membership_changes = []
        self._server.membership_status = self._server.network_status = 200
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

    def set_cluster_status(self, network=200, membership=200):
        self._server.network_status = network
        self._server.membership_status = membership

    def set_playlists(self, playlists: list[dict]):
        _Handler.playlists = playlists

    def set_trash(self, trash: list[dict]):
        _Handler.trash = trash

    def set_library(self, values: dict[str, list[str]], tracks: list[dict]):
        _Handler.values = values
        _Handler.tracks = tracks
