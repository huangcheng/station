#!/usr/bin/env python3
"""Reconcile one daily schedule against an existing playlist via the local API."""
import argparse
import datetime as dt
import http.client
import json
import os
import sys
from pathlib import Path
from zoneinfo import ZoneInfoNotFoundError


sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "console/backend"))
from app.program import current, selection


def reconcile(schedule, instant, request, apply=False):
    name, slot = selection(schedule, instant)
    start, entries = slot["start"], slot["entries"]
    path = "/playlists/" + name
    live = request("GET", path)
    if live["entries"] == entries and ("order" not in slot or live["order"] == slot["order"]):
        return f"{name} {start} already selected"
    order = slot.get("order", live["order"])
    draft = {"order": order, "entries": entries}
    preview = request("POST", "/playlists/preview", draft)
    if preview["tracks"] < 1:
        raise ValueError("Empty selection. Keeping the current playlist.")
    if apply:
        request("PUT", path, {"name": name, **draft})
    return f"{name} {start} {preview['tracks']} tracks ({'applied' if apply else 'preview'})"


def main(instant=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("file", type=Path)
    parser.add_argument("--port", type=int, default=9100)
    parser.add_argument("--apply", action="store_true", help="update the named playlist")
    args = parser.parse_args()
    token = os.environ["STATION_ADMIN_PASSWORD"]

    def request(method, path, data=None):
        conn = http.client.HTTPConnection("127.0.0.1", args.port, timeout=8)
        try:
            conn.request(method, path, json.dumps(data) if data else None,
                         {"Authorization": "Bearer " + token, "Content-Type": "application/json"})
            response = conn.getresponse()
            if response.status != 200:
                raise ValueError(f"{method} {path} returned HTTP {response.status}")
            return json.load(response)
        finally:
            conn.close()

    print(reconcile(json.loads(args.file.read_text()), instant or dt.datetime.now(dt.timezone.utc), request, args.apply))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, TypeError, KeyError, OSError, http.client.HTTPException, ZoneInfoNotFoundError) as exc:
        sys.exit(f"Schedule failed: {exc}")
