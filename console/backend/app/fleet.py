"""Measurements reported by managed agents, joined to the gateway's observations."""
import json
import time

from fastapi import APIRouter, Depends, HTTPException, Request
from pydantic import BaseModel, Field

from . import agent_updates
from .auth import require_session

router = APIRouter(prefix="/api/fleet", dependencies=[Depends(require_session)])
NODE = r"^[A-Za-z0-9_-]{1,64}@[A-Za-z0-9][A-Za-z0-9.-]{0,126}$"
MOUNT = r"^/[a-zA-Z0-9_-][a-zA-Z0-9_.-]{0,99}$"


class Metrics(BaseModel):
    agent: agent_updates.Agent | None = None
    manage: bool = False
    hosted: int | None = Field(default=None, ge=0)
    cpu: float | None = Field(default=None, ge=0, le=100)
    memory_bytes: int | None = Field(default=None, ge=0)
    uptime: int | None = Field(default=None, ge=0)
    version: str | None = Field(default=None, max_length=80)
    tx_bps: int | None = Field(default=None, ge=0)
    rx_bps: int | None = Field(default=None, ge=0)
    rtt_ms: int | None = Field(default=None, ge=0)
    mirror: str | None = Field(default=None, max_length=40)
    cert_expires: int | None = Field(default=None, ge=0)
    peers: list[str] = Field(default_factory=list, max_length=256)
    mounts: list[str] = Field(default_factory=list, max_length=256)


class Profile(BaseModel):
    node: str = Field(pattern=NODE)
    label: str = Field(default="", max_length=64)
    region: str = Field(default="", max_length=40)
    description: str = Field(default="", max_length=500)
    capacity: int | None = Field(default=None, ge=1, le=10000000)
    maintenance_until: int = Field(default=0, ge=0, le=4102444800)


def record(db, member_id, metrics, now):
    if metrics is None:
        return
    if any(len(s) > 256 for s in metrics.peers + metrics.mounts):
        raise HTTPException(422, "Report contains an oversized name")
    db.execute("INSERT OR REPLACE INTO reports VALUES(?,?,?)", (member_id, now, metrics.model_dump_json()))
    db.execute("DELETE FROM reports WHERE at < ?", (now - 86400,))


def profiles(db):
    return {r["node"]: json.loads(r["data"]) for r in db.execute("SELECT * FROM profiles")}


def members(db, now):
    rows = db.execute("""SELECT id,node,role,revision,phase,seen,mode,listeners,
        (SELECT data FROM reports WHERE member_id=m.id AND at>=? ORDER BY at DESC LIMIT 1) AS metrics
        FROM membership m ORDER BY node""", (now - 19,))
    result = {}
    for row in rows:
        item = dict(row)
        if item["seen"] is None or item["seen"] <= now - 20 or item["phase"] not in ("active", "draining", "pending"):
            item["metrics"] = item["listeners"] = item["mode"] = None
        if item["metrics"]:
            item["metrics"] = json.loads(item["metrics"])
        result[item["node"]] = item
    return result


@router.get("")
async def fleet(request: Request):
    from .cluster import snapshot
    from .tasks import listing
    network = await snapshot(request)
    now = int(time.time())
    with request.app.state.store.transaction() as db:
        result = {"network": network, "profiles": profiles(db), "members": members(db, now), "at": now}
        updates = agent_updates.listing(db, now)
        if updates:
            result["agent_updates"] = updates
        tasks = listing(db)
        if tasks:
            result["tasks"] = tasks
        return result


@router.get("/history")
def history(request: Request, node: str):
    with request.app.state.store.transaction() as db:
        rows = db.execute("""SELECT at,data FROM reports JOIN membership ON id=member_id
            WHERE node=? AND at>=? ORDER BY at DESC LIMIT 120""", (node, time.time()-86400))
        return [{"at": r["at"], "rtt_ms": json.loads(r["data"])["rtt_ms"]} for r in rows]


@router.put("/profile")
async def save_profile(request: Request, body: Profile):
    from .cluster import snapshot
    state = request.app.state
    async with state.membership_lock:
        net = await snapshot(request)
        known = net and body.node in {net["node"], *(p["node"] for p in net["peers"])}
        with state.store.transaction() as db:
            if not known and not db.execute("SELECT 1 FROM membership WHERE node=?", (body.node,)).fetchone():
                raise HTTPException(404, "Unknown node")
            db.execute("INSERT OR REPLACE INTO profiles VALUES(?,?)", (body.node, body.model_dump_json()))
    return body


@router.post("/{member_id}/agent")
async def switch_agent(member_id: int, body: agent_updates.Switch, request: Request):
    from .cluster import snapshot
    state = request.app.state
    async with state.membership_lock:
        network = await snapshot(request)
        with state.store.transaction() as db:
            member = next((m for m in members(db, int(time.time())).values() if m["id"] == member_id), None)
            agent_updates.enqueue(db, member, body, network)
    request.state.operation = f"Agent {body.action} on device {member_id} to {body.target[:12]}"
    return {"status": "Queued"}
