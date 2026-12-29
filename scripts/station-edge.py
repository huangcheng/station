#!/usr/bin/env python3
"""Claim an invitation once and renew a managed node's grant."""
import argparse
import getpass
import http.client
import json
import os
import sys
import time
from pathlib import Path
from urllib.parse import urlsplit


def request(conn, method, path, token, data=None):
    try:
        conn.request(method, path, json.dumps(data) if data is not None else None,
                     {"Authorization": "Bearer " + token, "Content-Type": "application/json"})
        response = conn.getresponse()
        if response.status == 401:
            raise PermissionError("Credential declined")
        if response.status != 200:
            raise ValueError(f"{path} returned HTTP {response.status}")
        return json.load(response)
    finally:
        conn.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("console", help="https://radio.example.com")
    parser.add_argument("--port", type=int, default=9101, help="Loopback station management port")
    parser.add_argument("--state", type=Path, required=True, help="Private node credential file")
    enroll = parser.add_mutually_exclusive_group()
    enroll.add_argument("--claim", action="store_true", help="Read the invitation at a hidden prompt")
    enroll.add_argument("--claim-only", action="store_true",
                        help="Save the credential and exit before starting the supervised service")
    args = parser.parse_args()
    base = urlsplit(args.console)
    if base.scheme != "https" or not base.hostname or base.username or base.path not in ("", "/") or base.query or base.fragment:
        parser.error("Use the console HTTPS origin")
    password = os.environ["STATION_ADMIN_PASSWORD"]

    def local(mode=None):
        conn = http.client.HTTPConnection("127.0.0.1", args.port, timeout=3)
        if mode is None:
            return request(conn, "GET", "/network", password)
        return request(conn, "PUT", "/network/lease", password, {"mode": mode})

    def console(action, token, body):
        conn = http.client.HTTPSConnection(base.hostname, base.port, timeout=5)
        return request(conn, "POST", "/api/edge/" + action, token, body)

    if args.claim or args.claim_only:
        info = local()
        if info.get("edge") is None or info["edge"]["mode"] != "isolated":
            parser.error("Start the node isolated with STATION_MANAGED_ROLE set first")
        if args.state.exists():
            parser.error("Choose an unused credential file")
        node = info["node"]
        role = info["edge"].get("role", "edge")
        token = getpass.getpass("Invitation: ") if sys.stdin.isatty() else sys.stdin.readline()
        claim = console("claim", token.strip(), {"node": node, "role": role})
        with os.fdopen(os.open(args.state, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "w") as f:
            json.dump({"node": node, "role": role, "origin": base.netloc, "token": claim["credential"]}, f)
        print("Awaiting operator approval.", flush=True)
        if args.claim_only:
            return
    if args.state.stat().st_mode & 0o077:
        parser.error("Credential file must be private to its owner")
    state = json.loads(args.state.read_text())
    if state["origin"] != base.netloc:
        parser.error("Credential is bound to a different console")
    while True:
        try:
            info = local()
            if info["node"] != state["node"] or info.get("edge") is None:
                sys.exit("Node identity or managed mode changed")
            if info["edge"].get("role", "edge") != state.get("role", "edge"):
                sys.exit("Role changed. Enroll again with the new role.")
            try:
                decision = console("heartbeat", state["token"], {"node": state["node"], **info["edge"]})
            except PermissionError:
                local("isolated")
                sys.exit("Membership revoked or expired")
            local(decision["mode"])
        except (OSError, ValueError, KeyError, http.client.HTTPException) as exc:
            print("Renewal failed, retrying:", type(exc).__name__, file=sys.stderr)
        time.sleep(5)


if __name__ == "__main__":
    main()
