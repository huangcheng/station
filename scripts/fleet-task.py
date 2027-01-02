#!/usr/bin/env python3
"""Advertise or approve a single inventory task. Run privately beside the Console database."""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import sqlite3
import time


def tool(name):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def revision(plan):
    if (plan["kind"] not in ("Publish", "Upgrade", "Rollback")
            or not re.fullmatch("[A-Za-z0-9][A-Za-z0-9 ._-]{0,59}", plan["label"])):
        raise ValueError("Invalid operation or label")
    return hashlib.sha256(json.dumps(plan, sort_keys=True).encode()).hexdigest()


def ready(db, plan, now, apply):
    identity = plan["member_id"]
    row = db.execute("SELECT * FROM membership WHERE id=? AND node=?", (identity, plan["node"])).fetchone()
    if not row or row["phase"] not in ("active", "draining"):
        raise ValueError("Membership unavailable")
    task = db.execute("SELECT * FROM fleet_tasks WHERE member_id=? AND label=?",
                      (identity, plan["label"])).fetchone()
    if not apply:
        if task and task["status"] == "Running":
            raise ValueError("Check the running operation")
        db.execute("INSERT OR REPLACE INTO fleet_tasks VALUES(?,?,?,?,'Ready',NULL,NULL)",
                   (identity, plan["label"], plan["kind"], revision(plan)))
        return
    if (not task or task["revision"] != revision(plan) or task["status"] != "Requested"
            or task["membership_revision"] != row["revision"] or not 0 <= now-task["requested"] < 300
            or not row["seen"] or now-row["seen"] >= 20 or row["mode"] != row["phase"]):
        raise ValueError("Need a fresh operator request and a current agent report")
    if plan["kind"] != "Publish":
        profile = db.execute("SELECT data FROM profiles WHERE node=?", (row["node"],)).fetchone()
        sample = db.execute("SELECT * FROM samples ORDER BY at DESC LIMIT 1").fetchone()
        report = db.execute("SELECT data FROM reports WHERE member_id=? AND at>? ORDER BY at DESC LIMIT 1",
                            (identity, now-20)).fetchone()
        if (not profile or json.loads(profile[0]).get("maintenance_until", 0) < now + 300
                or row["listeners"] != 0 or (row["role"] != "origin" and row["mode"] != "draining")
                or not sample or not sample["node"] or now-sample["at"] >= 20
                or any(m["owner"] == row["node"] for m in json.loads(sample["mounts"]))
                or not report or json.loads(report[0]).get("hosted") != 0
                or sample["node"] not in json.loads(report[0]).get("peers", [])):
            raise ValueError("Check maintenance window, drain, connectivity and hosted sources")
    if db.execute("SELECT 1 FROM fleet_tasks WHERE status='Running'").fetchone():
        raise ValueError("A fleet task is already running")
    db.execute("UPDATE fleet_tasks SET status='Running' WHERE member_id=? AND label=?", (identity, plan["label"]))


def execute(db, plan, apply=False):
    db.row_factory = sqlite3.Row
    with db:
        db.execute("BEGIN IMMEDIATE")
        ready(db, plan, int(time.time()), apply)
    if not apply:
        return
    outcome = "Check host"
    try:
        if plan["kind"] == "Publish":
            tool("publish-library").publish(Path(plan["source"]), Path(plan["destination"]), True)
            outcome = "Published"
        else:
            tool("fleet-rollout").deploy(plan["deployment"], True)
            outcome = "Healthy · verify playback"
    finally:
        with db:
            db.execute("""UPDATE fleet_tasks SET status=? WHERE member_id=? AND revision=? AND status='Running'""",
                       (outcome, plan["member_id"], revision(plan)))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("database", type=Path)
    parser.add_argument("plan", type=Path)
    parser.add_argument("--apply", action="store_true", help="Approve a fresh request after reviewing the private plan")
    args = parser.parse_args()
    if not args.database.is_file() or args.plan.stat().st_mode & 0o077:
        parser.error("Use the running Console database and a private mode 0600 plan")
    execute(sqlite3.connect(args.database), json.loads(args.plan.read_text()), args.apply)
