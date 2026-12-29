#!/usr/bin/env python3
"""Claim an invitation once and renew a managed node's grant."""
import argparse
import getpass
import http.client
import json
import os
import sys
import ssl
import threading
import re
import subprocess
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


def host_sample():
    """Linux host counters. No fabricated zeroes on unsupported hosts."""
    try:
        cpu = [int(v) for v in Path("/proc/stat").read_text().splitlines()[0].split()[1:9]]
        tx = rx = 0
        for line in Path("/proc/net/dev").read_text().splitlines()[2:]:
            iface, raw = line.split(":", 1)
            if iface.strip() != "lo":
                rx += int(raw.split()[0])
                tx += int(raw.split()[8])
        return time.monotonic(), sum(cpu), sum(cpu[3:5]), rx, tx
    except (OSError, ValueError, IndexError):
        return None


def measurements(info, previous, sample, rtt, expiry):
    result = {k: info.get(k) for k in ("memory_bytes", "version", "uptime")}
    result.update(peers=[p["node"] for p in info["peers"] if p["connected"]][:256],
                  mounts=[m["mount"] for m in info["mounts"] if len(m["mount"]) <= 256][:256],
                  rtt_ms=rtt, cert_expires=expiry)
    if previous and sample:
        elapsed, total, idle, rx, tx = [a-b for a, b in zip(sample, previous)]
        if total > 0 and 0 <= idle <= total:
            result["cpu"] = round(100 * (total-idle) / total, 1)
        if elapsed > 0 and min(rx, tx) >= 0:
            result.update(rx_bps=int(8*rx/elapsed), tx_bps=int(8*tx/elapsed))
    return result


def certificate_expiry():
    path = os.getenv("STATION_PUBLIC_CERT")
    if path:
        try:
            value = subprocess.check_output(["openssl", "x509", "-in", path, "-noout", "-enddate"],
                                            text=True, timeout=2, stderr=subprocess.DEVNULL)
            return ssl.cert_time_to_seconds(value.strip().split("=", 1)[1])
        except (OSError, ValueError, IndexError, subprocess.SubprocessError):
            print("Cannot read public certificate expiry", file=sys.stderr)
    return None


def mirror(target, selection, call):
    """Only write the preselected local standby. Keep playing on empty or unsafe updates."""
    if (not re.fullmatch("[a-z0-9-]{1,32}", target) or not selection["entries"] or
            selection["source"] == target or selection["order"] not in ("sorted", "shuffle") or
            any(e["type"] not in ("genre", "artist", "album") for e in selection["entries"])):
        raise ValueError("Invalid standby assignment")
    path = "/playlists/" + target
    live = call("GET", path)
    draft = {"order": selection["order"], "entries": selection["entries"]}
    if all(live[k] == v for k, v in draft.items()):
        return "Current"
    if call("POST", "/playlists/preview", draft)["tracks"] < 1:
        return "Empty selection"
    call("PUT", path, draft)
    return "Updated"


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
    credentials = os.environ.get("CREDENTIALS_DIRECTORY")
    password = ((Path(credentials) / "admin").read_text().rstrip("\r\n")
                if credentials else os.environ["STATION_ADMIN_PASSWORD"])

    def local(mode=None, removed=None):
        conn = http.client.HTTPConnection("127.0.0.1", args.port, timeout=3)
        if mode is None:
            return request(conn, "GET", "/network", password)
        lease = {"mode": mode}
        if removed is not None:
            lease["removed"] = removed
        return request(conn, "PUT", "/network/lease", password, lease)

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
    standby = os.getenv("STATION_STANDBY_PLAYLIST")
    mirror_result = None
    worker = None
    next_sync = 0

    def sync():
        nonlocal mirror_result

        def call(method, path, data=None):
            conn = http.client.HTTPConnection("127.0.0.1", args.port, timeout=3)
            return request(conn, method, path, password, data)
        try:
            selection = console("playlist", state["token"], {"node": state["node"], "role": state["role"]})
            mirror_result = mirror(standby, selection, call)
        except (OSError, ValueError, KeyError, TypeError, http.client.HTTPException):
            mirror_result = "Sync failed"
        print("Standby playlist", mirror_result, flush=True)

    previous = rtt = expiry = None
    check_cert = 0
    while True:
        try:
            info = local()
            if info["node"] != state["node"] or info.get("edge") is None:
                sys.exit("Node identity or managed mode changed")
            if info["edge"].get("role", "edge") != state.get("role", "edge"):
                sys.exit("Role changed. Enroll again with the new role.")
            if time.monotonic() >= check_cert:
                expiry = certificate_expiry()
                check_cert = time.monotonic() + 3600
            sample = host_sample()
            metrics = measurements(info, previous, sample, rtt, expiry)
            metrics["mirror"] = mirror_result
            previous = sample
            try:
                started = time.monotonic()
                decision = console("heartbeat", state["token"], {"node": state["node"], **info["edge"],
                                                                  "metrics": metrics})
                rtt = round((time.monotonic() - started)*1000)
            except PermissionError:
                local("isolated")
                sys.exit("Membership revoked or expired")
            local(decision["mode"], decision.get("removed"))
            if (standby and decision["mode"] in ("active", "draining") and time.monotonic() >= next_sync
                    and (worker is None or not worker.is_alive())):
                next_sync = time.monotonic() + 30
                worker = threading.Thread(target=sync, daemon=True)
                worker.start()
        except (OSError, ValueError, KeyError, http.client.HTTPException) as exc:
            print("Renewal failed, retrying:", type(exc).__name__, file=sys.stderr)
        time.sleep(5)


if __name__ == "__main__":
    main()
