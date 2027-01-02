"""Operator membership decisions and short-lived grants to managed nodes."""
import hashlib
import io
import re
import secrets
import time
import zipfile
from pathlib import Path
from typing import Literal

import httpx
from fastapi import APIRouter, Depends, Header, HTTPException, Request, Response
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field

from .auth import require_session
from . import agent_updates, fleet

operator = APIRouter(prefix="/api/cluster", dependencies=[Depends(require_session)])
agent = APIRouter(prefix="/api/edge")
INVITE_SECONDS = 900
FRESH_SECONDS = 20
TRANSITIONS = {
    "approve": ({"pending"}, "active"),
    "drain": ({"active"}, "draining"),
    "resume": ({"draining"}, "active"),
    "revoke": ({"invited", "pending", "active", "draining"}, "revoked"),
}


class Node(BaseModel):
    role: Literal["edge", "origin", "hybrid"] = "edge"
    node: str = Field(pattern=r"^[A-Za-z0-9_-]{1,64}@[A-Za-z0-9][A-Za-z0-9.-]{0,126}$")


class Invitation(Node):
    paired: bool = False


def installer():
    scripts = Path("/srv/scripts")
    if not scripts.is_dir():
        scripts = Path(__file__).resolve().parents[3] / "scripts"
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        for name in ("install-agent.py", "station-edge.py", "agent-runner.py"):
            archive.writestr(zipfile.ZipInfo(name), (scripts / name).read_bytes())
        archive.writestr(zipfile.ZipInfo("__main__.py"), """import runpy, sys, tempfile, zipfile
with tempfile.TemporaryDirectory() as folder, zipfile.ZipFile(sys.argv[0]) as archive:
    archive.extract('station-edge.py', folder)
    archive.extract('agent-runner.py', folder)
    runpy.run_path(archive.extract('install-agent.py', folder), run_name='__main__')
""")
    return buffer.getvalue()


@agent.get("/installer")
def download():
    return Response(installer(), media_type="application/zip", headers={"Cache-Control": "no-store"})


class Report(Node):
    metrics: fleet.Metrics | None = None
    mode: str = Field(pattern="^(active|draining|isolated)$")
    listeners: int = Field(ge=0, le=2147483647)


class Removal(Node):
    member_id: int | None
    revision: int | None
    mounts: list[str]
    record_only: bool


async def serialized(request: Request):
    # The single Console worker must not allow a new claim or role change
    # between checking a revision and receiving the gateway acknowledgement.
    async with request.app.state.membership_lock:
        yield


class Action(BaseModel):
    code: str = Field(default="", max_length=8)
    revision: int


def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()


def bearer(header):
    if not header.startswith("Bearer ") or len(header) < 40:
        raise HTTPException(401, "Invalid node credential")
    return digest(header[7:])


def event(db, node, action, actor, now):
    db.execute("INSERT INTO membership_events(node,action,actor,at) VALUES(?,?,?,?)",
               (node, action, actor, now))
    db.execute("DELETE FROM membership_events WHERE id <= (SELECT max(id)-10000 FROM membership_events)")


def expire(db, now):
    db.execute("DELETE FROM pairings WHERE member_id IN (SELECT id FROM membership WHERE phase='invited' AND expires<=?)", (now,))
    for row in db.execute("SELECT node FROM membership WHERE phase='invited' AND expires<=?", (now,)).fetchall():
        db.execute("UPDATE membership SET phase='expired',ticket=NULL,revision=revision+1 WHERE node=?", (row[0],))
        event(db, row[0], "expired", "timer", now)


async def snapshot(request):
    try:
        response = await request.app.state.station.get("/network")
        response.raise_for_status()
        return response.json()
    except (httpx.HTTPError, ValueError):
        return None


@operator.get("", dependencies=[Depends(serialized)])
async def overview(request: Request, response: Response):
    observation = await snapshot(request)
    now = int(time.time())
    with request.app.state.store.transaction() as db:
        expire(db, now)
        members = [dict(row) for row in db.execute(
            "SELECT id,node,role,phase,expires,revision,seen,mode,listeners, "
            "EXISTS(SELECT 1 FROM pairings WHERE member_id=membership.id) AS paired FROM membership ORDER BY node")]
        events = [dict(row) for row in db.execute(
            "SELECT * FROM membership_events ORDER BY id DESC LIMIT 30")]
    for row in members:
        if row.pop("paired"):
            row["paired"] = True
        row["fresh"] = row["seen"] is not None and now - row["seen"] < FRESH_SECONDS
        if not row["fresh"]:
            row["listeners"] = row["mode"] = None
    response.headers["Cache-Control"] = "no-store"
    return {"network": observation, "members": members, "events": events,
            "persistent": request.app.state.settings.database != ":memory:"}


@operator.post("/invite", status_code=201, dependencies=[Depends(serialized)])
async def invite(body: Invitation, request: Request, response: Response):
    network = await snapshot(request)
    if network is None:
        raise HTTPException(503, "Cannot verify the local node")
    if body.node == network["node"]:
        raise HTTPException(409, "The local station cannot enroll itself")
    if body.role == "edge" and any(m["owner"] == body.node for m in network["mounts"]):
        raise HTTPException(409, "Move this node's sources before enrolling it as a listener edge")
    now = int(time.time())
    extra = {"sha256": hashlib.sha256(installer()).hexdigest()} if body.paired else {}
    token = secrets.token_urlsafe(32)
    with request.app.state.store.transaction() as db:
        expire(db, now)
        db.execute("DELETE FROM membership WHERE node=? AND phase IN ('revoked','expired')", (body.node,))
        result = db.execute("""INSERT OR IGNORE INTO membership(node,role,phase,ticket,expires)
                            VALUES(?,?,'invited',?,?)""", (body.node, body.role, digest(token), now + INVITE_SECONDS))
        if not result.rowcount:
            raise HTTPException(409, "This node already has an invitation or membership")
        if body.paired:
            db.execute("INSERT INTO pairings(member_id) VALUES(?)", (result.lastrowid,))
        event(db, body.node, "invited", request.state.actor, now)
    response.headers["Cache-Control"] = "no-store"
    return {"node": body.node, "role": body.role, "token": token, "expires": now + INVITE_SECONDS, **extra}


@agent.post("/claim", dependencies=[Depends(serialized)])
def claim(body: Node, request: Request, response: Response, authorization: str = Header(default="")):
    now = int(time.time())
    credential = secrets.token_urlsafe(48)
    ticket = bearer(authorization)
    with request.app.state.store.transaction() as db:
        result = db.execute("""UPDATE membership SET ticket=NULL,credential=?,phase='pending',
            revision=revision+1 WHERE node=? AND role=? AND ticket=? AND phase='invited' AND expires>?""",
                            (digest(credential), body.node, body.role, ticket, now))
        if not result.rowcount:
            raise HTTPException(401, "Invalid or expired invitation")
        code = f"{secrets.randbelow(100000000):08d}"
        paired = db.execute("UPDATE pairings SET code=? WHERE member_id=(SELECT id FROM membership WHERE node=?)",
                            (digest(code), body.node)).rowcount
        event(db, body.node, "claimed", body.role, now)
    response.headers["Cache-Control"] = "no-store"
    return {"credential": credential, "phase": "pending", **({"code": code} if paired else {})}


@agent.post("/heartbeat")
def heartbeat(body: Report, request: Request, response: Response, authorization: str = Header(default="")):
    key = bearer(authorization)
    now = int(time.time())
    with request.app.state.store.transaction() as db:
        row = db.execute("""UPDATE membership SET seen=?,mode=?,listeners=?
                          WHERE node=? AND role=? AND credential=? AND phase IN ('pending','active','draining')
                          RETURNING phase,id,revision""", (now, body.mode, body.listeners, body.node, body.role, key)).fetchone()
        if not row:
            raise HTTPException(401, "Node access unavailable")
        fleet.record(db, row["id"], body.metrics, now)
        switch = agent_updates.heartbeat(db, row, body, now)
        removed = [r[0] for r in db.execute("SELECT node FROM removed_nodes WHERE node!=? ORDER BY node",
                                             (body.node,))]
    response.headers["Cache-Control"] = "no-store"
    return {"mode": "isolated" if row[0] == "pending" else row[0], "removed": removed, **switch}


async def update_gateway(request, name, removed):
    policy = {"node": name, "removed": removed}
    try:
        response = await request.app.state.station.send("PUT", "/network/membership", json=policy)
        response.raise_for_status()
        if response.json() == policy:
            return
    except (httpx.HTTPError, ValueError):
        pass
    raise HTTPException(502, "Gateway did not confirm the change. Check its version and storage, then retry.")


@operator.post("/remove", dependencies=[Depends(serialized)])
async def remove(body: Removal, request: Request):
    network = await snapshot(request)
    if network is None:
        raise HTTPException(503, "Cannot verify the gateway and affected mounts")
    if body.node == network["node"]:
        raise HTTPException(409, "The local gateway cannot remove itself")
    peer = next((p for p in network["peers"] if p["node"] == body.node), None)
    mounts = sorted(m["mount"] for m in network["mounts"] if m["owner"] == body.node)
    with request.app.state.store.transaction() as db:
        row = db.execute("SELECT id,revision,phase FROM membership WHERE node=?", (body.node,)).fetchone()
        expected = (row["id"], row["revision"]) if row else (None, None)
        if not row and not peer:
            raise HTTPException(404, "Node is no longer in this fleet")
        if (body.member_id, body.revision) != expected or sorted(body.mounts) != mounts:
            raise HTTPException(409, "Membership or mount ownership changed. Review this node again.")

    # A never-connected invitation has no distribution configuration to remove.
    claimed = row and (row["phase"] in ("pending", "active", "draining") or
                       (row["phase"] == "revoked" and row["revision"] > 2))
    exclude = bool(claimed or peer or mounts)
    if body.record_only == exclude:
        raise HTTPException(409, "Peer status changed. Review this node again.")
    if exclude:
        await update_gateway(request, body.node, True)
    with request.app.state.store.transaction() as db:
        db.execute("DELETE FROM agent_updates WHERE member_id=?", (body.member_id,))
        db.execute("DELETE FROM fleet_tasks WHERE member_id=?", (body.member_id,))
        db.execute("DELETE FROM device_programs WHERE member_id=?", (body.member_id,))
        db.execute("DELETE FROM pairings WHERE member_id=?", (body.member_id,))
        db.execute("DELETE FROM membership WHERE node=?", (body.node,))
        db.execute("DELETE FROM profiles WHERE node=?", (body.node,))
        if exclude:
            db.execute("INSERT OR IGNORE INTO removed_nodes VALUES(?)", (body.node,))
        event(db, body.node, "remove" if exclude else "forget", request.state.actor, int(time.time()))
    return {"node": body.node, "removed": True}


@operator.post("/{member_id}/{action}", dependencies=[Depends(serialized)])
async def change(member_id: int, action: str, body: Action, request: Request):
    if action not in TRANSITIONS:
        raise HTTPException(404, "Unknown action")
    allowed, phase = TRANSITIONS[action]
    now = int(time.time())
    with request.app.state.store.transaction() as db:
        expire(db, now)
        row = db.execute("SELECT * FROM membership WHERE id=?", (member_id,)).fetchone()
        if not row or row["revision"] != body.revision or row["phase"] not in allowed:
            raise HTTPException(409, "Membership changed. Refresh and review this node again.")
        if row["role"] == "origin" and action == "drain":
            raise HTTPException(409, "An origin has no local listeners to drain")
        pairing = db.execute("SELECT * FROM pairings WHERE member_id=?", (member_id,)).fetchone()
        if action == "approve" and pairing:
            if row["expires"] <= now or pairing["attempts"] >= 5:
                raise HTTPException(409, "Pairing expired. Revoke and invite this device again.")
            if not secrets.compare_digest(pairing["code"], digest(body.code)):
                db.execute("UPDATE pairings SET attempts=attempts+1 WHERE member_id=?", (member_id,))
                return JSONResponse({"detail": "Incorrect device code"}, status_code=409)
        restore = action == "approve" and db.execute(
            "SELECT 1 FROM removed_nodes WHERE node=?", (row["node"],)).fetchone()
    if restore:
        await update_gateway(request, row["node"], False)
    with request.app.state.store.transaction() as db:
        if restore:
            db.execute("DELETE FROM removed_nodes WHERE node=?", (row["node"],))
        db.execute("DELETE FROM pairings WHERE member_id=?", (member_id,))
        if phase == "revoked":
            db.execute("DELETE FROM agent_updates WHERE member_id=?", (member_id,))
            db.execute("DELETE FROM fleet_tasks WHERE member_id=?", (member_id,))
            db.execute("DELETE FROM device_programs WHERE member_id=?", (member_id,))
            db.execute("UPDATE membership SET credential=NULL,ticket=NULL WHERE id=?", (member_id,))
        db.execute("UPDATE membership SET phase=?,revision=revision+1 WHERE id=?", (phase, member_id))
        verb = "cancel" if action == "revoke" and row["phase"] == "invited" else action
        event(db, row["node"], verb, request.state.actor, now)
    return {"node": row["node"], "phase": phase}


@agent.post("/playlist")
async def mirror_playlist(body: Node, request: Request, response: Response, authorization: str = Header(default="")):
    """Only an approved, explicitly assigned secondary can read the portable selection."""
    state = request.app.state
    key = bearer(authorization)

    def permitted():
        with state.store.transaction() as db:
            return db.execute("""SELECT 1 FROM membership WHERE node=? AND role=? AND credential=?
                AND phase IN ('active','draining') AND seen>?""",
                              (body.node, body.role, key, time.time()-FRESH_SECONDS)).fetchone()

    name = state.settings.mirrors.get(body.node)
    if (body.role == "edge" or not permitted() or not name
            or not re.fullmatch(r"[a-z0-9-]{1,32}", name)):
        raise HTTPException(403, "No playlist assignment")
    try:
        playlist = (await state.station.get("/playlists/" + name)).raise_for_status().json()
        entries = [{"type": e["type"], "value": e["value"]} for e in playlist["entries"]]
        order = playlist["order"]
    except (httpx.HTTPError, KeyError, ValueError, TypeError):
        raise HTTPException(502, "Primary playlist unavailable")
    if not entries or any(e["type"] not in ("artist", "album", "genre") for e in entries):
        raise HTTPException(409, "Playlist requires portable album, genre or artist selectors")
    if not permitted():
        raise HTTPException(403, "Assignment expired")
    response.headers["Cache-Control"] = "no-store"
    return {"source": name, "order": order, "entries": entries}
