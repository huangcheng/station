#!/usr/bin/env python3
"""Claim an invitation once and renew a managed node's grant."""
import argparse
import getpass
import hashlib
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
from urllib.parse import urlencode, urlsplit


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
    if info.get("node") and all(m.get("owner") for m in info["mounts"]):
        result["hosted"] = sum(m["owner"] == info["node"] for m in info["mounts"])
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


def version(data):
    fields = ("roots",) if "roots" in data else ("name", "order", "entries")
    selected = {key: data[key] for key in fields}
    return hashlib.sha256(json.dumps(selected, sort_keys=True).encode()).hexdigest()


def manage(command, call, allowed, standby=None):
    """Only known playlist and media operations may reach the loopback API."""
    method, path = command["method"], command["path"]
    body = command.get("body") or {}
    if not isinstance(body, dict):
        raise ValueError("Invalid selection")
    playlist = re.fullmatch(r"/playlists/([a-z0-9-]{1,32})", path)

    def failure(message):
        return 409, {"detail": message}

    if method == "GET":
        if path in ("/library/genres", "/library/artists", "/library/albums", "/playlists"):
            return call(method, path)
        if path == "/library/tracks":
            query = command.get("query", "")
            return call(method, path + ("?" + urlencode({"q": query}) if query else ""))
        if playlist or path == "/library/roots":
            status, data = call(method, path)
            if status == 200:
                data["revision"] = version(data)
                if not playlist:
                    data["allowed"] = sorted(allowed)
            return status, data
        raise ValueError("Unavailable operation")

    if method == "PUT" and path == "/library/roots":
        status, current = call("GET", path)
        if status != 200 or version(current) != body.get("revision"):
            return failure("Folders changed. Reload before editing.")
        roots = body.get("roots")
        if (not allowed or not isinstance(roots, list) or any(r not in allowed for r in roots)
                or not set(current["roots"]).issubset(allowed)):
            return failure("Use only folders approved on the device.")
        status, saved = call("PUT", path, {"roots": roots})
        if status == 200:
            saved.update(revision=version(saved), allowed=sorted(allowed))
        return status, saved

    if method == "POST" and re.fullmatch(r"/playlists/[a-z0-9-]{1,32}/skip", path):
        return call(method, path)
    if method in ("PUT", "DELETE") and playlist:
        if playlist[1] == standby:
            return failure("This playlist is managed by a standby assignment.")
        status, current = call("GET", path)
        if status != 200 or body.get("revision") != version(current):
            return failure("Playlist changed. Reload before editing.")
        if method == "DELETE":
            return call(method, path)
        if body.get("name") != playlist[1]:
            raise ValueError("Playlist name mismatch")
    elif method == "POST" and path == "/playlists":
        if not re.fullmatch(r"[a-z0-9-]{1,32}", body.get("name", "")):
            raise ValueError("Invalid playlist name")
        if body["name"] == standby:
            return failure("Reserved for standby playout.")
    elif method != "POST" or path != "/playlists/preview":
        raise ValueError("Unavailable operation")

    entries = body.get("entries")
    if (body.get("order") not in ("shuffle", "sorted") or not isinstance(entries, list)
            or any(not isinstance(e, dict) or e.get("type") not in ("genre", "artist", "album", "track", "folder")
                   or not isinstance(e.get("value"), str) or not e["value"].strip() for e in entries)):
        raise ValueError("Invalid playlist selection")
    draft = {"order": body["order"], "entries": entries}
    status, preview = call("POST", "/playlists/preview", draft)
    if path == "/playlists/preview" or status != 200:
        return status, preview
    if preview["tracks"] < 1:
        return failure("No playable tracks on this device. Current selection preserved.")
    return call(method, path, dict(draft, name=body["name"]))


def control_loop(state, console, local, port, password, allowed, standby):
    """Separate from lease renewal. A missing reply never retries a live operation."""
    identity = {"node": state["node"], "role": state["role"]}

    def call(method, path, data=None):
        if method != "GET" and path != "/playlists/preview":
            check = console("work", state["token"], dict(identity, confirm=packet["nonce"]))
            if check.get("confirmed") != packet["nonce"] or local()["edge"]["mode"] != "active":
                return 409, {"detail": "Command expired"}
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
        try:
            conn.request(method, path, None if data is None else json.dumps(data),
                         {"Authorization": "Bearer " + password, "Content-Type": "application/json"})
            reply = conn.getresponse()
            payload = reply.read(8*1024*1024 + 1)
            if len(payload) > 8*1024*1024:
                return 422, {"detail": "Library too large. Narrow the search."}
            if reply.status not in (200, 201, 204, 400, 404, 409, 422):
                return 502, {"detail": "Local station unavailable"}
            return reply.status, json.loads(payload) if payload else None
        finally:
            conn.close()

    while True:
        try:
            packet = console("work", state["token"], identity)
            if not packet:
                continue
            info = local()
            if (info.get("node") != identity["node"] or info["edge"]["mode"] != "active"
                    or info["edge"]["role"] != identity["role"]):
                return
            try:
                status, body = manage(packet["command"], call, allowed, standby)
            except (ValueError, KeyError, TypeError):
                status, body = 422, {"detail": "Device rejected this request"}
            console("work", state["token"], dict(identity, result={
                "nonce": packet["nonce"], "status": status, "body": body}))
        except PermissionError:
            return
        except (OSError, ValueError, KeyError, TypeError, http.client.HTTPException):
            time.sleep(2)


def agent_info(build):
    info = {"current": build}
    if "STATION_RUNNER_FD" not in os.environ:
        return info
    root = Path(os.environ["STATION_AGENT_ROOT"])
    staged = root / "staged"
    state = Path(os.environ["STATE_DIRECTORY"]) / "selection.json"
    if state.is_file():
        saved = json.loads(state.read_text())
        if saved["current"] == build:
            info.update(saved)
    if staged.is_file():
        target = staged.read_text().strip()
        if target != build and re.fullmatch("[0-9a-f]{64}", target):
            info["staged"] = target
    return info


def notify_runner(info, decision):
    if "STATION_RUNNER_FD" not in os.environ:
        return False
    fd = int(os.environ["STATION_RUNNER_FD"])
    job = decision.get("agent")
    if (job and decision["mode"] == "active" and job["current"] == info["current"]
            and job["target"] and job["target"] in (info.get("staged"), info.get("previous"))
            and job["id"] not in (info.get("applied"), info.get("failed"))):
        os.write(fd, json.dumps(job).encode())
        return True
    if decision["mode"] == "active":
        os.write(fd, b"+")
    return False


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("console", help="https://radio.example.com")
    parser.add_argument("--port", type=int, default=9101, help="Loopback station management port")
    parser.add_argument("--state", type=Path, required=True, help="Private node credential file")
    parser.add_argument("--manage", action="store_true", help="Allow remote playlist control and catalog reads")
    parser.add_argument("--allow-root", action="append", default=[], help="Exact station-visible media root")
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
        if "code" in claim:
            print("Pairing code:", claim["code"], flush=True)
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
    managed = args.manage and state.get("role") in ("hybrid", "origin")
    controller = None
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

    build = hashlib.sha256(Path(__file__).read_bytes()).hexdigest()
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
            metrics["manage"] = managed
            metrics["agent"] = agent_info(build)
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
            if notify_runner(metrics["agent"], decision):
                return
            if managed and decision["mode"] == "active" and (not controller or not controller.is_alive()):
                controller = threading.Thread(target=control_loop, daemon=True, args=(
                    state, console, local, args.port, password, set(args.allow_root), standby))
                controller.start()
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
