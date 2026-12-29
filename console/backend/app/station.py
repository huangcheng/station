"""The one place that calls the station's API.

Every request carries the admin password as a bearer token. The client
is instrumented through opentelemetry-instrumentation-httpx, so each
call is a client span carrying traceparent, and the station's side of a
request joins the console's trace.

Errors are not caught here: an unreachable station raises
httpx.ConnectError, and the route decides what that means to a browser.
"""

from __future__ import annotations

import httpx


class Station:
    def __init__(self, base_url: str, password: str, http: httpx.AsyncClient | None = None):
        self.base_url = base_url.rstrip("/")
        self._password = password
        self._headers = {"Authorization": f"Bearer {password}"}
        self._http = http

    @property
    def password(self) -> str:
        """The configured password, for the service's own checks."""
        return self._password

    def _client(self) -> httpx.AsyncClient:
        if self._http is None:
            self._http = httpx.AsyncClient(timeout=10.0)
        return self._http

    def _url(self, path: str) -> str:
        # absolute, so it works with a client the caller made too
        return f"{self.base_url}/{path.lstrip('/')}"

    async def get(self, path: str, params: dict | None = None) -> httpx.Response:
        return await self._client().get(self._url(path), params=params, headers=self._headers)

    async def send(self, method: str, path: str, json=None) -> httpx.Response:
        return await self._client().request(method, self._url(path), json=json, headers=self._headers)

    async def close(self):
        if self._http is not None:
            await self._http.aclose()
            self._http = None
