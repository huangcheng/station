"""Single policy writer. Live sources always have distinct mount names."""
import json
import re
import time
from pathlib import Path

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from fastapi.responses import FileResponse, RedirectResponse
from pydantic import BaseModel, Field, model_validator

from .auth import require_session
from .fleet import MOUNT, members, profiles

router = APIRouter()
operator = APIRouter(prefix="/api/routes", dependencies=[Depends(require_session)])
NAME = r"^[a-z0-9][a-z0-9-]{0,31}$"


class Channel(BaseModel):
    name: str = Field(pattern=NAME)
    label: str = Field(min_length=1, max_length=80)
    primary: str = Field(pattern=MOUNT)
    standby: str | None = Field(default=None, pattern=MOUNT)
    live: str | None = Field(default=None, pattern=MOUNT)
    starts: int = Field(default=0, ge=0, le=4102444800)
    ends: int = Field(default=0, ge=0, le=4102444800)
    enabled: bool = False
    revision: int = Field(ge=0)

    @model_validator(mode="after")
    def validate_sources(self):
        mounts = [m for m in (self.primary, self.standby, self.live) if m]
        if len(set(mounts)) != len(mounts):
            raise ValueError("Each source needs a distinct mount")
        if self.live and (not self.starts or self.ends <= self.starts):
            raise ValueError("Set a start and end for the live window")
        return self


def rules(db):
    return [json.loads(r[0]) for r in db.execute("SELECT data FROM channels ORDER BY name")]


def choose(rule, network, unhealthy, now):
    available = {}
    for m in network.get("mounts", []):
        if not m.get("hidden", True) and m["mount"] not in unhealthy:
            available.setdefault(m["mount"], []).append(m["owner"])
    choices = []
    if rule["starts"] <= now < rule["ends"]:
        choices.append(("Live", rule["live"]))
    choices += [("Primary", rule["primary"]), ("Standby", rule["standby"])]
    for reason, mount in choices:
        if mount and len(available.get(mount, [])) == 1:
            return mount, reason
    return None, "Unavailable"


def recovery(rule, selected, network, unhealthy, now):
    """Replay selection for new tunes without the selected source's owner."""
    if not selected:
        return None
    owner = next((m["owner"] for m in network["mounts"]
                  if m["mount"] == selected and not m.get("hidden", True)), None)
    if not owner:
        return None
    remaining = [m for m in network["mounts"] if m.get("owner") and m["owner"] != owner]
    target, reason = choose(rule, {"mounts": remaining}, unhealthy, now)
    return dict(owner=owner, target=target, reason=reason)


def routes(state, network, now):
    with state.store.transaction() as db:
        unhealthy = {r[0][6:] for r in db.execute(
            "SELECT subject FROM incidents WHERE subject LIKE 'Audio %' AND closed IS NULL")}
        result = []
        for rule in rules(db):
            selected, reason = choose(rule, network, unhealthy, now) if rule["enabled"] else (None, "Disabled")
            last = db.execute("SELECT * FROM switches WHERE name=? ORDER BY id DESC LIMIT 1",
                              (rule["name"],)).fetchone()
            if not last or (last["selected"], last["reason"]) != (selected, reason):
                db.execute("INSERT INTO switches(name,at,selected,reason) VALUES(?,?,?,?)",
                           (rule["name"], now, selected, reason))
                db.execute("DELETE FROM switches WHERE id <= (SELECT max(id)-2000 FROM switches)")
            result.append(dict(rule, selected=selected, reason=reason,
                               recovery=recovery(rule, selected, network, unhealthy, now)))
        return result


def refresh(state, snapshot=None):
    now = int(time.time())
    if snapshot is not None:
        state.route_network = snapshot
        state.route_seen = now
    state.routes = routes(state, state.route_network, now)


def current(state):
    return state.routes if time.time() - state.route_seen < 90 else []


@operator.get("")
async def read(request: Request):
    from .cluster import snapshot
    state = request.app.state
    network = await snapshot(request)
    if network is not None:
        refresh(state, network)
    return {"rules": state.routes, "known": [m["mount"] for m in (network or {}).get("mounts", [])
                                             if not m.get("hidden", True)],
            "available": state.settings.database != ":memory:", "online": network is not None}


@operator.put("")
async def save(request: Request, channel: Channel):
    state = request.app.state
    if state.settings.database == ":memory:":
        raise HTTPException(409, "Routing needs persistent Console storage")
    with state.store.transaction() as db:
        previous = db.execute("SELECT revision FROM channels WHERE name=?", (channel.name,)).fetchone()
        if channel.revision != (previous[0] if previous else 0):
            raise HTTPException(409, "This channel changed. Refresh before editing.")
        channel.revision += 1
        db.execute("INSERT OR REPLACE INTO channels VALUES(?,?,?)",
                   (channel.name, channel.revision, channel.model_dump_json()))
    refresh(state)
    return channel


def candidates_for(state, mount, now):
    """Only administrator-supplied public HTTPS origins may receive redirects."""
    with state.store.transaction() as db:
        nodes, labels = members(db, now), profiles(db)
    candidates = []
    for name, origin in state.settings.public_origins.items():
        if not re.fullmatch(r"https://[a-zA-Z0-9.-]+(?::[0-9]{1,5})?", origin):
            continue
        member = nodes.get(name)
        profile = labels.get(name, {})
        if (not member or member["phase"] != "active" or member["mode"] != "active"
                or member["role"] == "origin" or profile.get("maintenance_until", 0) > now):
            continue
        metrics = member["metrics"] or {}
        capacity = profile.get("capacity")
        used = member["listeners"]
        if not capacity or used is None or used >= capacity or mount not in metrics.get("mounts", []):
            continue
        if not any(p["node"] == name and p["connected"] for p in state.route_network.get("peers", [])):
            continue
        rtt = metrics.get("rtt_ms")
        candidates.append((profile.get("region", ""), used/capacity, rtt if rtt is not None else 99999, origin))
    return candidates


def edge(state, mount, region, now):
    candidates = [(not region or area.casefold() != region.casefold(), load, rtt, origin)
                  for area, load, rtt, origin in candidates_for(state, mount, now)]
    return min(candidates)[-1] if candidates else ""


@router.get("/api/channels")
def directory(request: Request, response: Response):
    response.headers["Cache-Control"] = "no-store"
    state = request.app.state
    with state.store.transaction() as db:
        labels = profiles(db)
    regions = sorted({labels[n]["region"] for n in state.settings.public_origins if labels.get(n, {}).get("region")})
    return [{"name": r["name"], "label": r["label"], "mount": r["selected"], "mode": r["reason"],
             "regions": regions, "artwork": "/api/artwork/" + r["name"] if cover(state, r["name"]) else None}
            for r in current(state) if r["enabled"]]


@router.get("/api/regions/{name}")
def measurements(request: Request, name: str, response: Response):
    state = request.app.state
    rule = next((r for r in current(state) if r["enabled"] and r["name"] == name), None)
    if not rule or not rule["selected"]:
        return []
    response.headers["Cache-Control"] = "no-store"
    return [{"region": area, "origin": origin}
            for area, _, _, origin in candidates_for(state, rule["selected"], int(time.time())) if area][:12]


@router.get("/api/tune/{name}")
def tune(request: Request, name: str, region: str = "", gateway: bool = False):
    state = request.app.state
    rule = next((r for r in current(state) if r["enabled"] and r["name"] == name), None)
    if not rule or not rule["selected"]:
        raise HTTPException(503, "Channel unavailable")
    path = rule["selected"]
    origin = "" if gateway else edge(state, path, region[:40], int(time.time()))
    return RedirectResponse(origin + path, status_code=307,
                            headers={"Cache-Control": "no-store", "Referrer-Policy": "no-referrer"})


def cover(state, name):
    source = state.settings.artwork_dir
    if source and re.fullmatch(NAME, name):
        root = Path(source).resolve()
        for suffix in (".webp", ".jpg", ".png"):
            file = root / (name + suffix)
            if file.is_file() and not file.is_symlink() and file.stat().st_size <= 4_000_000:
                return file


@router.get("/api/artwork/{name}")
def artwork(request: Request, name: str):
    file = cover(request.app.state, name)
    if file:
        return FileResponse(file, headers={"Cache-Control": "public, max-age=60",
                                           "X-Content-Type-Options": "nosniff"})
    raise HTTPException(404, "No artwork")
