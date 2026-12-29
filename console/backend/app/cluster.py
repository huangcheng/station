"""Operator membership decisions and short-lived grants to managed nodes."""
import hashlib
import secrets
import time
from typing import Literal

import httpx
from fastapi import APIRouter, Depends, Header, HTTPException, Request, Response
from pydantic import BaseModel, Field

from .auth import require_session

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


class Report(Node):
    mode: str = Field(pattern="^(active|draining|isolated)$")
    listeners: int = Field(ge=0, le=2147483647)


class Action(BaseModel):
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


@operator.get("")
async def overview(request: Request, response: Response):
    observation = await snapshot(request)
    now = int(time.time())
    with request.app.state.store.transaction() as db:
        expire(db, now)
        members = [dict(row) for row in db.execute(
            "SELECT id,node,role,phase,expires,revision,seen,mode,listeners FROM membership ORDER BY node")]
        events = [dict(row) for row in db.execute(
            "SELECT * FROM membership_events ORDER BY id DESC LIMIT 30")]
    for row in members:
        row["fresh"] = row["seen"] is not None and now - row["seen"] < FRESH_SECONDS
        if not row["fresh"]:
            row["listeners"] = row["mode"] = None
    response.headers["Cache-Control"] = "no-store"
    return {"network": observation, "members": members, "events": events,
            "persistent": request.app.state.settings.database != ":memory:"}


@operator.post("/invite", status_code=201)
async def invite(body: Node, request: Request, response: Response):
    network = await snapshot(request)
    if network is None:
        raise HTTPException(503, "Cannot verify the local node")
    if body.node == network["node"]:
        raise HTTPException(409, "The local station cannot enroll itself")
    if body.role == "edge" and any(m["owner"] == body.node for m in network["mounts"]):
        raise HTTPException(409, "Move this node's sources before enrolling it as a listener edge")
    now = int(time.time())
    token = secrets.token_urlsafe(32)
    with request.app.state.store.transaction() as db:
        expire(db, now)
        db.execute("DELETE FROM membership WHERE node=? AND phase IN ('revoked','expired')", (body.node,))
        result = db.execute("""INSERT OR IGNORE INTO membership(node,role,phase,ticket,expires)
                            VALUES(?,?,'invited',?,?)""", (body.node, body.role, digest(token), now + INVITE_SECONDS))
        if not result.rowcount:
            raise HTTPException(409, "This node already has an invitation or membership")
        event(db, body.node, "invited", request.state.actor, now)
    response.headers["Cache-Control"] = "no-store"
    return {"node": body.node, "role": body.role, "token": token, "expires": now + INVITE_SECONDS}


@agent.post("/claim")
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
        event(db, body.node, "claimed", body.role, now)
    response.headers["Cache-Control"] = "no-store"
    return {"credential": credential, "phase": "pending"}


@agent.post("/heartbeat")
def heartbeat(body: Report, request: Request, response: Response, authorization: str = Header(default="")):
    key = bearer(authorization)
    now = int(time.time())
    with request.app.state.store.transaction() as db:
        row = db.execute("""UPDATE membership SET seen=?,mode=?,listeners=?
                          WHERE node=? AND role=? AND credential=? AND phase IN ('pending','active','draining')
                          RETURNING phase""", (now, body.mode, body.listeners, body.node, body.role, key)).fetchone()
        if not row:
            raise HTTPException(401, "Node access unavailable")
    response.headers["Cache-Control"] = "no-store"
    return {"mode": "isolated" if row[0] == "pending" else row[0]}


@operator.post("/{member_id}/{action}")
def change(member_id: int, action: str, body: Action, request: Request):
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
        if phase == "revoked":
            db.execute("UPDATE membership SET credential=NULL,ticket=NULL WHERE id=?", (member_id,))
        db.execute("UPDATE membership SET phase=?,revision=revision+1 WHERE id=?", (phase, member_id))
        event(db, row["node"], action, request.state.actor, now)
    return {"node": row["node"], "phase": phase}
