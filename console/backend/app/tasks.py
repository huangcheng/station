"""Operator requests for named, locally provisioned fleet operations."""
import time

from fastapi import APIRouter, Depends, HTTPException, Request
from pydantic import BaseModel

from . import cluster
from .auth import require_session

router = APIRouter(prefix="/api/fleet", dependencies=[Depends(require_session)])


def listing(db):
    return [dict(row) for row in db.execute("""
        SELECT member_id,label,kind,revision,status FROM fleet_tasks ORDER BY label
    """)]


class Task(BaseModel):
    label: str
    revision: str


@router.post("/{member_id}/task")
async def request_task(member_id: int, body: Task, request: Request):
    if not 0 < member_id <= 2**63-1:
        raise HTTPException(404, "Unknown device")
    state = request.app.state
    network = await cluster.snapshot(request)
    now = int(time.time())
    with state.store.transaction() as db:
        task = db.execute("SELECT * FROM fleet_tasks WHERE member_id=? AND label=? AND revision=?",
                          (member_id, body.label, body.revision)).fetchone()
        row = db.execute("SELECT * FROM membership WHERE id=?", (member_id,)).fetchone()
        if (not task or not row or row["phase"] not in ("active", "draining") or not row["seen"]
                or row["seen"] <= now - cluster.FRESH_SECONDS or row["mode"] != row["phase"]
                or task["status"] != "Ready"):
            raise HTTPException(409, "Check the task and refresh this node")
        if task["kind"] != "Publish":
            if (not network or not any(p["connected"] and p["node"] == row["node"] for p in network["peers"])
                    or any(m["owner"] == row["node"] for m in network["mounts"])):
                raise HTTPException(409, "Verify connectivity and move hosted sources first")
        request.state.operation = f"Request {task['kind']} {body.label} on device {member_id}"
        db.execute("""UPDATE fleet_tasks SET status='Requested', requested=?, membership_revision=?
                      WHERE member_id=? AND label=?""", (now, row["revision"], member_id, body.label))
    return {"requested": True}
