"""One supervised agent switch at a time, bound to one membership revision."""
import secrets
import time
from typing import Annotated, Literal

from fastapi import HTTPException
from pydantic import BaseModel, Field

Build = Annotated[str, Field(pattern=r"^[0-9a-f]{64}$")]
RequestId = Annotated[str, Field(pattern=r"^[0-9a-f]{32}$")]


class Agent(BaseModel):
    current: Build
    staged: Build | None = None
    previous: Build | None = None
    applied: RequestId | None = None
    failed: RequestId | None = None


class Switch(BaseModel):
    revision: int
    action: Literal["upgrade", "rollback"]
    current: Build
    target: Build


def expire(db, now):
    db.execute("""UPDATE agent_updates SET status='Unconfirmed' WHERE status IN ('Queued','Checking')
        AND (requested <= ? OR NOT EXISTS (SELECT 1 FROM membership m WHERE m.id=member_id
        AND m.phase='active' AND m.revision=agent_updates.revision))""", (now - 60,))


def listing(db, now):
    expire(db, now)
    return [dict(row) for row in db.execute("""SELECT member_id,action,target,status,requested
        FROM agent_updates JOIN membership ON member_id=membership.id ORDER BY requested DESC""")]


def enqueue(db, member, body, network):
    now = int(time.time())
    expire(db, now)
    if db.execute("SELECT 1 FROM agent_updates WHERE status IN ('Queued','Checking')").fetchone():
        raise HTTPException(409, "Wait for the current agent check before switching another device")
    if not member or not network or not any(
            p["connected"] and p["node"] == member["node"] for p in network["peers"]):
        raise HTTPException(409, "Check the gateway connection")
    info = (member["metrics"] or {}).get("agent") or {}
    slot = "staged" if body.action == "upgrade" else "previous"
    if (member["revision"] != body.revision or member["phase"] != "active" or member["mode"] != "active"
            or info.get("current") != body.current or body.current == body.target or info.get(slot) != body.target):
        raise HTTPException(409, "Refresh the device and check its approved builds")
    db.execute("""INSERT OR REPLACE INTO agent_updates
        (member_id,revision,job,action,current,target,status,requested)
        VALUES(?,?,?,?,?,?,'Queued',?)""", (member["id"], body.revision, secrets.token_hex(16),
                                            body.action, body.current, body.target, now))


def heartbeat(db, row, body, now):
    job = db.execute("""SELECT * FROM agent_updates WHERE member_id=?
                        AND status IN ('Queued','Checking')""", (row["id"],)).fetchone()
    if not job:
        return {}
    info = body.metrics.agent if body.metrics else None
    if (now - job["requested"] >= 60 or row["revision"] != job["revision"]
            or row["phase"] != "active" or body.mode != "active" or not info):
        status = "Unconfirmed"
    elif job["status"] == "Checking":
        if info.applied == job["job"] and info.current == job["target"]:
            status = "Confirmed"
        elif info.failed == job["job"] and info.current == job["current"]:
            status = "Restored"
        else:
            return {}
    else:
        target = info.staged if job["action"] == "upgrade" else info.previous
        status = "Checking" if info.current == job["current"] and target == job["target"] else "Unconfirmed"
    db.execute("UPDATE agent_updates SET status=? WHERE job=?", (status, job["job"]))
    if status == "Checking":
        return {"agent": {"id": job["job"], "target": job["target"], "current": job["current"]}}
    return {}
