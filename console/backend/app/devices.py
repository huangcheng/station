"""Member-bound control requests. Only the node can open a connection to its station."""
import asyncio
import datetime as dt
import json
import re
import secrets
import time

import httpx
from fastapi import APIRouter, Depends, Header, HTTPException, Request, Response
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field

from . import cluster, fleet
from .auth import require_session

operator = APIRouter(prefix="/api/devices", dependencies=[Depends(require_session)])
NAME = r"[a-z0-9-]{1,32}"
TIMEOUT = 15


def member(state, identity, credential=None):
    if not 0 < identity <= 2**63-1:
        raise HTTPException(404, "Unknown device")
    with state.store.transaction() as db:
        row = db.execute("""SELECT m.*, (SELECT data FROM reports WHERE member_id=m.id
            AND at>=? ORDER BY at DESC LIMIT 1) AS report FROM membership m
            WHERE m.id=?""", (time.time()-cluster.FRESH_SECONDS, identity)).fetchone()
    if (not row or row["phase"] != "active" or row["role"] not in ("origin", "hybrid")
            or (credential and credential != row["credential"])):
        raise HTTPException(403, "Device access unavailable")
    if (row["mode"] != "active" or not row["seen"] or time.time()-row["seen"] >= cluster.FRESH_SECONDS
            or not row["report"] or not json.loads(row["report"]).get("manage")):
        raise HTTPException(409, "Device offline or remote programming disabled")
    return row


class Result(BaseModel):
    nonce: str = Field(min_length=32, max_length=64)
    status: int = Field(ge=200, le=599)
    body: dict | list | None = None


class Poll(cluster.Node):
    result: Result | None = None
    confirm: str | None = Field(default=None, min_length=32, max_length=64)


class Bridge:
    """One event loop, one Console worker. Never replay skips or hold writes across restarts."""
    def __init__(self):
        self.pending = {}
        self.waiting = {}
        self.issued = {}

    async def send(self, state, identity, command):
        row = member(state, identity)
        if len(self.pending) >= 256 or sum(item[0] == identity for item in self.pending.values()) >= 24:
            raise HTTPException(429, "Device busy. Retry shortly.")
        nonce = secrets.token_urlsafe(24)
        future = asyncio.get_running_loop().create_future()
        self.pending[nonce] = (identity, row["revision"], command, future)
        if identity in self.waiting:
            self.waiting[identity].set()
        try:
            return await asyncio.wait_for(future, TIMEOUT)
        except asyncio.TimeoutError:
            raise HTTPException(504, "No confirmation from device. Refresh before retrying.")
        finally:
            self.pending.pop(nonce, None)
            self.issued.pop(nonce, None)

    def confirm(self, state, identity, key, nonce):
        row = member(state, identity, key)
        job = self.pending.get(nonce)
        if (not job or job[:3] != (identity, row["revision"], None)
                or job[3].done() or nonce not in self.issued):
            raise HTTPException(409, "Device command expired")
        command = self.issued.pop(nonce)
        self.check_program(state, identity, command)
        return {"confirmed": nonce}

    @staticmethod
    def check_program(state, identity, command):
        if (command["method"] in ("PUT", "DELETE") and command["path"].startswith("/playlists/")
                and "program_revision" not in command):
            program = schedule(state, identity)["schedule"] or {}
            if program.get("enabled") and command["path"] == "/playlists/" + program["playlist"]:
                raise HTTPException(409, "Disable automatic programming before editing this playlist.")
        if ("program_revision" in command and
                command["program_revision"] != schedule(state, identity)["revision"]):
            raise HTTPException(409, "Schedule changed")

    async def exchange(self, state, identity, key, result):
        row = member(state, identity, key)
        if result:
            job = self.pending.get(result.nonce)
            if result.status < 400 and result.nonce in self.issued:
                raise HTTPException(409, "Missing device confirmation")
            if job and job[:3] == (identity, row["revision"], None) and not job[3].done():
                job[3].set_result(result)
                return {}
            raise HTTPException(409, "Expired or mismatched response")
        if identity in self.waiting:
            raise HTTPException(409, "Another agent is waiting")
        wake = self.waiting[identity] = asyncio.Event()
        try:
            if not any(i == identity and cmd for i, _, cmd, _ in self.pending.values()):
                try:
                    await asyncio.wait_for(wake.wait(), 3)
                except asyncio.TimeoutError:
                    return {}
            row = member(state, identity, key)
            for nonce, (i, revision, command, future) in self.pending.items():
                if i == identity and command and revision == row["revision"] and not future.done():
                    try:
                        self.check_program(state, identity, command)
                    except HTTPException as exc:
                        future.set_exception(exc)
                        continue
                    if command["method"] != "GET" and command["path"] != "/playlists/preview":
                        self.issued[nonce] = command
                    self.pending[nonce] = (i, revision, None, future)
                    return {"nonce": nonce, "command": command}
            return {}
        finally:
            self.waiting.pop(identity, None)


@cluster.agent.post("/work")
async def work(body: Poll, request: Request, response: Response, authorization: str = Header(default="")):
    state = request.app.state
    key = cluster.bearer(authorization)
    with state.store.transaction() as db:
        row = db.execute("SELECT id FROM membership WHERE node=? AND role=? AND credential=?",
                         (body.node, body.role, key)).fetchone()
    if not row:
        raise HTTPException(401, "Credential declined")
    response.headers["Cache-Control"] = "no-store"
    if body.confirm:
        return state.bridge.confirm(state, row["id"], key, body.confirm)
    return await state.bridge.exchange(state, row["id"], key, body.result)


@operator.get("")
def destinations(request: Request):
    with request.app.state.store.transaction() as db:
        profiles = fleet.profiles(db)
        members = fleet.members(db, time.time())
    return [dict(id=m["id"], node=node, label=profiles.get(node, {}).get("label") or node,
                 ready=bool(m["phase"] == m["mode"] == "active" and (m["metrics"] or {}).get("manage")))
            for node, m in members.items() if m["role"] != "edge" and m["phase"] in ("active", "draining")]


class Device:
    """Small private station adapter shared by the editor and the scheduler."""
    def __init__(self, state, identity):
        self.state = state
        self.id = identity
        self.revision = None

    async def get(self, path):
        return await self.send("GET", path)

    async def send(self, method, path, json=None, query=""):
        command = dict(method=method, path=path, body=json, query=query)
        if method == "PUT" and hasattr(self, "program_revision"):
            if self.program_revision != schedule(self.state, self.id)["revision"]:
                raise HTTPException(409, "Schedule changed during preview")
            command["program_revision"] = self.program_revision
        if method == "PUT" and self.revision:
            command["body"] = dict(json, revision=self.revision)
        result = await self.state.bridge.send(self.state, self.id, command)
        if method == "GET" and path.startswith("/playlists/") and result.status == 200:
            if not isinstance(result.body, dict) or not result.body.get("revision"):
                raise HTTPException(502, "Incomplete playlist response")
            self.revision = result.body["revision"]
        if result.status not in (200, 201, 204, 400, 404, 409, 422, 502, 503):
            raise HTTPException(502, "Device rejected the operation")
        return httpx.Response(result.status, json=result.body,
                              request=httpx.Request(method, "http://device.local" + path))


def schedule(state, identity):
    with state.store.transaction() as db:
        row = db.execute("SELECT * FROM device_programs WHERE member_id=?", (identity,)).fetchone()
    return {"schedule": json.loads(row["data"]) if row else None,
            "revision": row["revision"] if row else 0, "available": state.settings.database != ":memory:",
            "status": row["status"] if row else "Disabled"}


@operator.get("/{member_id}/schedule")
def read_schedule(member_id: int, request: Request):
    member(request.app.state, member_id)
    return schedule(request.app.state, member_id)


@operator.put("/{member_id}/schedule")
async def save_schedule(member_id: int, request: Request):
    from .operations import validated_schedule
    state = request.app.state
    value = await validated_schedule(request)
    revision = value.pop("revision", None)
    member(state, member_id)
    if type(revision) is not int or "standby_source" in value:
        raise HTTPException(422, "Use the device schedule revision")
    if value.get("public"):
        raise HTTPException(422, "Public guides are published on the gateway")
    return await store_program(state, member_id, value, revision)


async def store_program(state, member_id, value, revision):
    async with state.program_lock:
        member(state, member_id)
        if state.settings.database == ":memory:":
            raise HTTPException(409, "Configure persistent Console storage first")
        if revision != schedule(state, member_id)["revision"]:
            raise HTTPException(409, "Schedule changed. Reload this device before saving.")
        status = "Pending" if value.get("enabled") else "Disabled"
        with state.store.transaction() as db:
            db.execute("INSERT OR REPLACE INTO device_programs VALUES (?,?,?,?)",
                       (member_id, json.dumps(value), revision + 1, status))
    return {"saved": True}


@operator.post("/{member_id}/schedule/preview")
async def preview_schedule(member_id: int, request: Request):
    from .operations import preview
    return await preview(request, Device(request.app.state, member_id))


class Standby(BaseModel):
    revision: int
    source: str = Field(pattern=r"^[a-z0-9-]{1,32}$")
    target: str = Field(pattern=r"^[a-z0-9-]{1,32}$")


async def portable(state, source):
    live = (await state.station.get("/playlists/" + source)).raise_for_status().json()
    entries = [{"type": item["type"], "value": item["value"]} for item in live["entries"]]
    if not entries or any(e["type"] not in ("genre", "artist", "album") for e in entries):
        raise HTTPException(409, "Use a gateway playlist with only genre, artist or album selectors")
    return {"order": live["order"], "entries": entries}


@operator.put("/{member_id}/standby")
async def assign(member_id: int, body: Standby, request: Request):
    state = request.app.state
    member(state, member_id)
    if body.source == body.target:
        raise HTTPException(409, "Standby needs a distinct mount")
    station = Device(state, member_id)
    try:
        draft = await portable(state, body.source)
        (await station.get("/playlists/" + body.target)).raise_for_status()
        result = (await station.send("POST", "/playlists/preview", json=draft)).raise_for_status()
        if result.json()["tracks"] < 1:
            raise HTTPException(409, "No matching tracks on the standby")
    except (httpx.HTTPError, ValueError, KeyError, TypeError):
        raise HTTPException(409, "Check both playlists and the standby library")
    value = {"playlist": body.target, "standby_source": body.source, "enabled": True}
    return await store_program(state, member_id, value, body.revision)


async def update_schedule(state, identity):
    from .operations import reconcile
    current = schedule(state, identity)
    if not current["schedule"] or not current["schedule"].get("enabled"):
        return
    try:
        station = Device(state, identity)
        station.program_revision = current["revision"]
        value = current["schedule"]
        source = value.get("standby_source")
        if source:
            draft = await portable(state, source)
            value = dict(playlist=value["playlist"], timezone="UTC", daily=[dict(start="00:00", **draft)])
        status = await reconcile(state, value, dt.datetime.now(dt.timezone.utc), station)
        if source and status.endswith("selected"):
            status = f"Following /{source} on /{value['playlist']}"
    except (HTTPException, httpx.HTTPError, KeyError, ValueError, TypeError):
        status = "Device unavailable or selection failed · retrying"
    with state.store.transaction() as db:
        db.execute("UPDATE device_programs SET status=? WHERE member_id=? AND revision=?",
                   (status, identity, current["revision"]))


async def run_schedules(state):
    while True:
        with state.store.transaction() as db:
            ids = [r[0] for r in db.execute("""SELECT member_id FROM device_programs
                JOIN membership ON membership.id=member_id WHERE phase='active'""")]
        await asyncio.gather(*(update_schedule(state, identity) for identity in ids))
        await asyncio.sleep(30)


def permitted(method, path):
    if method == "GET":
        return re.fullmatch(r"/library/(roots|albums|artists|genres|tracks)|/playlists(/" + NAME + ")?", path)
    if method == "POST":
        return re.fullmatch(r"/playlists(/preview|/" + NAME + "/skip)?", path)
    return (method == "PUT" and path == "/library/roots" or
            method in ("PUT", "DELETE") and re.fullmatch(r"/playlists/" + NAME, path))


@operator.get("/{member_id}/{action:path}")
@operator.post("/{member_id}/{action:path}")
@operator.put("/{member_id}/{action:path}")
@operator.delete("/{member_id}/{action:path}")
async def control(member_id: int, action: str, request: Request):
    state = request.app.state
    method, path = request.method, "/" + action
    if member_id < 1 or member_id > 2**63-1 or not permitted(method, path):
        raise HTTPException(404, "Unsupported device operation")
    request.state.operation = f"{method} device {member_id} {path}"
    device = Device(state, member_id)
    target = member(state, member_id)
    body = None
    if method != "GET" and not re.fullmatch(r"/playlists/[^/]+/skip", path):
        try:
            body = await request.json()
            if not isinstance(body, dict):
                raise ValueError()
        except ValueError:
            raise HTTPException(422, "Expected a JSON object")
    if method == "POST" and path == "/playlists":
        name = body.get("name")
        if not isinstance(name, str) or name in ("new", "preview") or not re.fullmatch(NAME, name):
            raise HTTPException(422, "Invalid mount name")
        network = await cluster.snapshot(request)
        if not network or not any(p["node"] == target["node"] and p["connected"] for p in network["peers"]):
            raise HTTPException(409, "Connect the device to the gateway before creating a mount")
        if any(m["mount"] == "/" + name for m in network["mounts"]):
            raise HTTPException(409, "Mount already in use")
    Bridge.check_program(state, member_id, {"method": method, "path": path})
    answer = await device.send(method, path, body, request.query_params.get("q", "")[:256])
    if answer.status_code == 204:
        return Response(status_code=204)
    return JSONResponse(answer.json(), status_code=answer.status_code, headers={"Cache-Control": "no-store"})
