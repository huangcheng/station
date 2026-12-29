"""The service's own routes: a gate in front of the station's API.

The service adds no transformation and no field. It holds the session,
so the browser never holds the admin password, and every call it makes
is traced; what comes back from the station is what the browser gets,
including the station's own errors and their messages.

An unreachable station is one answer everywhere, so a page can show
"the station cannot be reached" rather than a stack trace.
"""

from __future__ import annotations

import httpx
from fastapi import APIRouter, HTTPException, Request
from fastapi import Response
from fastapi.responses import JSONResponse
from opentelemetry import trace

from .auth import Session

router = APIRouter(dependencies=[Session], prefix="/api")


async def forward(request: Request, method: str, path: str, params: dict | None = None,
                  json=None, station_path: str | None = None) -> JSONResponse:
    """Call the station and pass its answer through. `station_path` is the
    path on the station when it differs from the console's own."""
    station = request.app.state.station
    # the console's paths carry /api; the station's do not
    target = station_path if station_path is not None else path.removeprefix("/api")
    span = trace.get_current_span()
    if span is not trace.INVALID_SPAN:
        span.set_attribute("station.path", target)
        span.set_attribute("station.method", method)
    unreachable = {"error": "station_unreachable", "message": "the station cannot be reached"}
    try:
        r = (await station.get(target, params) if method == "GET"
             else await station.send(method, target, json=json))
    except httpx.HTTPError:
        # cannot connect, timed out, or closed the connection mid-answer
        if span is not trace.INVALID_SPAN:
            span.set_attribute("station.unreachable", True)
        return JSONResponse(status_code=502, content=unreachable)
    if r.status_code == 204 or not r.content:
        # no content: a 204 with a JSON body is not a 204
        return Response(status_code=204) if r.status_code == 204 else JSONResponse(status_code=r.status_code, content=None)
    try:
        body = r.json()
    except ValueError:
        # not JSON: a proxy's error page in front of the station, or an
        # answer cut short. Say what a person can act on, and keep the
        # station's own status.
        if span is not trace.INVALID_SPAN:
            span.set_attribute("station.not_json", True)
        return JSONResponse(status_code=502, content=unreachable)
    return JSONResponse(status_code=r.status_code, content=body,
                        headers={"Content-Type": r.headers.get("content-type", "application/json")})


@router.get("/network")
async def network(request: Request):
    return await forward(request, "GET", "/network")


@router.get("/playlists")
async def playlists(request: Request):
    return await forward(request, "GET", "/playlists")


@router.get("/problems")
async def problems(request: Request):
    return await forward(request, "GET", "/library/problems")


@router.post("/playlists/{name}/skip")
async def skip(request: Request, name: str):
    return await forward(request, "POST", f"/api/playlists/{name}/skip",
                         station_path=f"/playlists/{name}/skip")


@router.post("/playlists/preview")
async def preview_playlist(request: Request):
    """The compose page's preview: a draft's selectors, resolved, unsaved.

    Before the /playlists/{name} routes, since "preview" is a verb.
    """
    return await forward(request, "POST", "/api/playlists/preview",
                         json=(await request.json()),
                         station_path="/playlists/preview")


@router.post("/playlists")
async def create_playlist(request: Request):
    return await forward(request, "POST", "/api/playlists", json=(await request.json()))


@router.get("/playlists/{name}")
async def one_playlist(request: Request, name: str):
    return await forward(request, "GET", f"/api/playlists/{name}")


@router.put("/playlists/{name}")
async def replace_playlist(request: Request, name: str):
    return await forward(request, "PUT", f"/api/playlists/{name}", json=(await request.json()))


@router.delete("/playlists/{name}")
async def delete_playlist(request: Request, name: str):
    return await forward(request, "DELETE", f"/api/playlists/{name}")


@router.get("/library/roots")
async def library_roots(request: Request):
    return await forward(request, "GET", "/api/library/roots")


@router.put("/library/roots")
async def replace_roots(request: Request):
    return await forward(request, "PUT", "/api/library/roots", json=(await request.json()))


@router.delete("/library/tracks")
async def delete_track(request: Request):
    """The ref travels in the body: a path full of slashes and spaces need
    never be encoded by the browser. The service encodes it for the station."""
    ref = (await request.json())["ref"]
    from urllib.parse import quote
    return await forward(request, "DELETE", "/api/library/tracks",
                         station_path=f"/library/tracks/{quote(ref, safe='')}")


@router.get("/library/tracks")
async def library_tracks(request: Request):
    return await forward(request, "GET", "/api/library/tracks", params=dict(request.query_params))


@router.get("/library/{what}")
async def library_values(request: Request, what: str):
    if what not in ("artists", "albums", "genres"):
        raise HTTPException(status_code=404, detail="no such library view")
    return await forward(request, "GET", f"/api/library/{what}")


@router.get("/trash")
async def trash(request: Request):
    return await forward(request, "GET", "/api/trash")


@router.post("/trash/empty")
async def empty_trash(request: Request):
    return await forward(request, "POST", "/api/trash/empty")


@router.post("/trash/{id}/restore")
async def restore(request: Request, id: str):
    return await forward(request, "POST", f"/api/trash/{id}/restore")


@router.get("/audit")
async def audit(request: Request):
    return await forward(request, "GET", "/api/audit", params=dict(request.query_params))


@router.get("/logs")
async def logs(request: Request):
    return await forward(request, "GET", "/logs", params=dict(request.query_params))
