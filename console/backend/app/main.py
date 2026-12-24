"""The console's service. Every route is under /api; the session gates
everything but /api/health and /api/login.

The app is built by `create_app`, which uvicorn calls with `--factory`
at start-up, when the environment is present: building it at import
would demand the secrets from every test that imports the module.
"""

from __future__ import annotations

from fastapi import FastAPI

from .config import Settings


def create_app(settings: Settings | None = None) -> FastAPI:
    """Build the app. A test passes its own Settings; production reads
    the environment."""
    settings = settings if settings is not None else Settings()
    app = FastAPI(title="station console", docs_url=None, redoc_url=None)
    app.state.settings = settings

    @app.get("/api/health")
    def health() -> dict:
        return {"status": "ok"}

    return app
