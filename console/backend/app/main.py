"""Console service. Management routes require an authenticated session.

The app is built by `create_app`, which uvicorn calls with `--factory`
at start-up, when the environment is present: building it at import
would demand the secrets from every test that imports the module.
"""

from __future__ import annotations

import asyncio
import os
import re
from pathlib import Path

from fastapi import FastAPI, Request, Response
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles

from .state import State
from . import cluster, operations, imports, telemetry, fleet, monitor, routing, devices, tasks
from .auth import Auth, clear_cookie, set_cookie, station_error
from .proxy import router as proxy_router
from .config import Settings
from .station import Station


def mount_app(app: FastAPI) -> None:
    """Serve the built app when it is where the image puts it. The /api
    routes are already registered, so they win; everything else is the
    app's index, so a deep link lands on its page. Without a build, in
    the backend's tests and in dev, nothing is mounted."""
    dist = Path(os.environ.get("STATION_STATIC_DIR", "dist"))
    index = dist / "index.html"
    if not index.is_file():
        return
    app.mount("/assets", StaticFiles(directory=dist / "assets"), name="assets")

    @app.get("/{path:path}", include_in_schema=False)
    def spa(path: str):
        if path.startswith("api/"):
            return JSONResponse(status_code=404, content={"error": "not_found"})
        candidate = dist / path
        if path and candidate.resolve().is_relative_to(dist.resolve()) and candidate.is_file():
            return FileResponse(candidate)
        return FileResponse(index)


def create_app(settings: Settings | None = None, tracer_provider=None) -> FastAPI:
    """Build the app. A test passes its own Settings, and may pass the
    tracer provider the app should report through; production reads the
    environment and configures its own."""
    settings = settings if settings is not None else Settings()
    app = FastAPI(lifespan=operations.lifespan, title="station console", docs_url=None, redoc_url=None)
    app.state.settings = settings
    app.state.store = State(settings.database)
    app.state.membership_lock = asyncio.Lock()
    app.state.program_lock = asyncio.Lock()
    app.state.program_status = "Disabled"
    # Telemetry first: the httpx instrumentation wraps the client class
    # when it is installed, so a station client made before it would call
    # the station outside the request's trace.
    app.state.tracer = tracer_provider if tracer_provider is not None else telemetry.configure(settings)
    app.state.station = Station(settings.station_url, settings.admin_password)
    app.state.auth = Auth(app.state.station, settings.session_secret, settings.username,
                          settings.observer_username, settings.observer_password,
                          state=app.state.store, accounts=settings.accounts, admin_totp=settings.admin_totp)
    app.include_router(proxy_router)
    app.include_router(cluster.operator)
    app.state.bridge = devices.Bridge()
    app.include_router(devices.operator)
    app.include_router(cluster.agent)
    app.state.routes = []
    app.state.route_network = {}
    app.state.route_seen = 0
    app.include_router(fleet.router)
    app.include_router(tasks.router)
    app.include_router(monitor.router)
    app.include_router(routing.operator)
    app.include_router(routing.router)
    app.include_router(operations.router)
    app.include_router(imports.router)

    @app.middleware("http")
    async def audit(request: Request, call_next):
        response = await call_next(request)
        actor = getattr(request.state, "actor", None)
        if actor and request.method in {"POST", "PUT", "DELETE"}:
            route = request.scope["route"].path
            name = request.path_params.get("name", "")
            if re.fullmatch("[a-z0-9-]{1,32}", name):
                route = route.replace("{name}", name)
            route = route.replace("{member_id}", str(request.path_params.get("member_id", "")))
            operation = getattr(request.state, "operation", request.method + " " + route)
            app.state.store.record(actor, operation, response.status_code)
        return response

    @app.get("/api/radio/{name}")
    def guide(name: str):
        return operations.public_guide(app.state, name)

    @app.get("/api/health")
    def health() -> dict:
        return {"status": "ok"}

    @app.post("/api/login")
    async def login(request: Request, response: Response) -> Response:
        body = await request.json()
        username = body.get("username", "")
        password = body.get("password", "")
        try:
            ok = await app.state.auth.sign(username, password, body.get("code", ""))
        except Exception as e:  # noqa: BLE001
            reply = station_error(e)
            if isinstance(reply, JSONResponse):
                return reply
            raise e
        if not ok:
            return JSONResponse(status_code=401, content={"error": "bad_credentials"})
        set_cookie(response, app.state.auth.issue(ok, username), secure=request.url.scheme == "https")
        response.status_code = 204
        return response

    @app.post("/api/logout")
    def logout(request: Request, response: Response) -> Response:
        token = request.cookies.get("station_session")
        if token:
            app.state.auth.revoke(token)
            app.state.auth.forget_expired()
        clear_cookie(response)
        response.status_code = 204
        return response

    @app.get("/api/session")
    def session(request: Request) -> dict:
        role = app.state.auth.role(request.cookies.get("station_session"))
        if not role:
            return JSONResponse(status_code=401, content={"error": "unauthorized"})
        return {"authenticated": True, "role": role}

    # The catch-all goes last: it would otherwise take /api/health and the
    # other routes declared on the app itself, which Starlette matches in
    # order.
    mount_app(app)
    # And the instrumentation after every route: it wraps the routing
    # middleware as it stands when installed, so a route added later runs
    # outside the server span, and its calls to the station become roots.
    telemetry.instrument(app)
    return app
