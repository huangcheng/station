"""The console's service. Every route is under /api; the session gates
everything but /api/health and /api/login.

The app is built by `create_app`, which uvicorn calls with `--factory`
at start-up, when the environment is present: building it at import
would demand the secrets from every test that imports the module.
"""

from __future__ import annotations

import httpx
from fastapi import FastAPI, Request, Response
from fastapi.responses import JSONResponse

from . import telemetry
from .auth import Auth, clear_cookie, set_cookie, station_error
from .proxy import router as proxy_router
from .config import Settings
from .station import Station


def create_app(settings: Settings | None = None) -> FastAPI:
    """Build the app. A test passes its own Settings; production reads
    the environment."""
    settings = settings if settings is not None else Settings()
    app = FastAPI(title="station console", docs_url=None, redoc_url=None)
    app.state.settings = settings
    app.state.station = Station(settings.station_url, settings.admin_password)
    app.state.auth = Auth(app.state.station, settings.session_secret)
    app.state.tracer = telemetry.configure(settings)
    telemetry.instrument(app)
    app.include_router(proxy_router)

    @app.get("/api/health")
    def health() -> dict:
        return {"status": "ok"}

    @app.post("/api/login")
    async def login(request: Request, response: Response) -> Response:
        body = await request.json()
        password = body.get("password", "")
        try:
            ok = await app.state.auth.sign(password)
        except Exception as e:  # noqa: BLE001
            reply = station_error(e)
            if isinstance(reply, JSONResponse):
                return reply
            raise e
        if not ok:
            return JSONResponse(status_code=401, content={"error": "bad_password"})
        set_cookie(response, app.state.auth.issue(), secure=request.url.scheme == "https")
        response.status_code = 204
        return response

    @app.post("/api/logout")
    def logout(request: Request, response: Response) -> Response:
        token = request.cookies.get("station_session")
        if token:
            app.state.auth.revoke(token)
        clear_cookie(response)
        response.status_code = 204
        return response

    @app.get("/api/session")
    def session(request: Request) -> dict:
        if not app.state.auth.verify(request.cookies.get("station_session")):
            return JSONResponse(status_code=401, content={"error": "unauthorized"})
        return {"authenticated": True}

    return app
