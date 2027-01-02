"""One console worker samples the connected node and reconciles opt-in programming."""
import asyncio
import datetime as dt
import logging
import re
import time
from contextlib import asynccontextmanager, suppress

import httpx
from fastapi import APIRouter, HTTPException, Request

from . import monitor, routing, devices
from .program import current, guide, selection, timeline
from .auth import Session

router = APIRouter(dependencies=[Session], prefix="/api")

logger = logging.getLogger(__name__)


@router.get("/dj")
async def assigned(request: Request):
    app = request.app.state
    mounts = app.auth.accounts[request.state.actor].mounts
    try:
        response = await app.station.get("/playlists")
        response.raise_for_status()
        return [{"mount": p["mount"], "status": p["status"], "title": (p.get("now") or {}).get("title")}
                for p in response.json() if p["mount"] in mounts]
    except (httpx.HTTPError, ValueError):
        raise HTTPException(502, "Station unavailable")


@router.get("/changes")
def changes(request: Request):
    return request.app.state.store.changes()


@router.get("/network/history")
def history(request: Request):
    return request.app.state.store.history()


@router.get("/schedule")
def schedule(request: Request):
    state = request.app.state
    return {"available": state.settings.database != ":memory:", "schedule": state.store.schedule(),
            "status": state.program_status}


async def validated_schedule(request):
    try:
        value = await request.json()
        current(value, dt.datetime.now(dt.timezone.utc))
        if any(type(value.get(key, False)) is not bool for key in ("enabled", "public")):
            raise ValueError()
    except (KeyError, TypeError, ValueError, AttributeError):
        raise HTTPException(422, "Check playlist, timezone, weekdays, start times and selectors")
    return value


@router.post("/schedule/preview")
async def preview_schedule(request: Request):
    """Read-only selection preview, bounded independently of the number of slots."""
    return await preview(request, request.app.state.station)


async def preview(request, station):
    value = await validated_schedule(request)
    now = dt.datetime.now(dt.timezone.utc)
    windows = list(timeline(value, now))
    result = []
    try:
        live = (await station.get("/playlists/" + value["playlist"])).raise_for_status().json()
        order = live["order"]
        for local, slot in windows[:12]:
            draft = {"order": slot.get("order", order), "entries": slot["entries"]}
            response = await station.send("POST", "/playlists/preview", json=draft)
            tracks = response.raise_for_status().json()["tracks"]
            if tracks:
                order = draft["order"]
            result.append(dict(at=local.isoformat(timespec="minutes"), order=order,
                               label=slot.get("label") or slot["start"], tracks=tracks))
    except (httpx.HTTPError, ValueError, KeyError, TypeError):
        raise HTTPException(502, "Check the playlist name and station connection")
    return {"windows": result, "remaining": len(windows) - len(result)}


@router.put("/schedule")
async def save_schedule(request: Request):
    state = request.app.state
    if state.settings.database == ":memory:":
        raise HTTPException(409, "Configure a persistent console database first")
    value = await validated_schedule(request)
    async with state.program_lock:
        state.store.save(value)
        state.program_status = "Pending" if value.get("enabled") else "Disabled"
    return {"saved": True}


def public_guide(state, name):
    value = state.store.schedule()
    if not value or not value.get("enabled") or not value.get("public") or value["playlist"] != name:
        return {"programs": [], "recent": []}
    return {**guide(value, dt.datetime.now(dt.timezone.utc)), "recent": state.store.recent(name)}


async def reconcile(state, schedule, now, station=None):
    station = station or state.station
    name, slot = selection(schedule, now)
    start, entries = slot["start"], slot["entries"]
    path = "/playlists/" + name
    live = (await station.get(path)).raise_for_status().json()
    title = (live.get("now") or {}).get("title")
    if (schedule.get("public") and live.get("status") == "playing" and isinstance(title, str)
            and title and not re.search(r"[/\\@]|://", title)):
        state.store.title(name, title[:200], int(now.timestamp()))
    order = slot.get("order", live["order"])
    if live["entries"] != entries or live["order"] != order:
        draft = {"order": order, "entries": entries}
        preview = (await station.send("POST", "/playlists/preview", json=draft)).raise_for_status()
        if preview.json()["tracks"] < 1:
            return "Empty selection · keeping current playlist"
        result = await station.send("PUT", path, json={"name": name, **draft})
        target = f"device {station.id} " if isinstance(station, devices.Device) else ""
        state.store.record("scheduler", "PUT " + target + path, result.status_code)
        result.raise_for_status()
    return f"{name} · {start} selected"


async def observe(state):
    next_program = 0
    while True:
        try:
            snapshot = (await state.station.get("/network")).raise_for_status().json()
            if not isinstance(snapshot, dict) or not isinstance(snapshot.get("mounts"), list):
                snapshot = {}
        except (httpx.HTTPError, ValueError):
            snapshot = {}
        if snapshot.get("node"):
            routing.refresh(state, snapshot)
        elif time.time()-state.route_seen >= 90:
            routing.refresh(state, {})
        if time.monotonic() < next_program:
            await asyncio.sleep(5)
            continue
        state.store.sample(snapshot, int(time.time()))
        next_program = time.monotonic()+30
        async with state.program_lock:
            value = state.store.schedule()
            if value and value.get("enabled"):
                try:
                    state.program_status = await reconcile(state, value, dt.datetime.now(dt.timezone.utc))
                except (httpx.HTTPError, ValueError, KeyError, TypeError):
                    state.program_status = "Selection failed · retrying"
                    logger.warning("Scheduled playlist update failed")
        await asyncio.sleep(5)


@asynccontextmanager
async def lifespan(app):
    state = app.state
    tasks = []
    if state.settings.database != ":memory:":
        tasks = [asyncio.create_task(observe(state)), asyncio.create_task(monitor.watch(state)),
                 asyncio.create_task(devices.run_schedules(state))]
    try:
        yield
    finally:
        for task in tasks:
            task.cancel()
        for task in tasks:
            with suppress(asyncio.CancelledError):
                await task
        await state.station.close()
        state.store.db.close()
