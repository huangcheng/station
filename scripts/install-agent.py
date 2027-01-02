#!/usr/bin/env python3
"""Enroll a provisioned Station release and run its agent under systemd."""
import argparse
import hashlib
import ipaddress
import json
import secrets
import http.client
import time
import os
from pathlib import Path
import re
import tempfile
import subprocess
import sys


def unit(origin, port, manage=False, roots=()):
    flags = " --manage" if manage else ""
    for path in roots:
        if not manage or not re.fullmatch(r"/[A-Za-z0-9_./-]+", path) or ".." in Path(path).parts or Path(path) == Path("/"):
            raise ValueError("Use simple absolute paths with --manage")
        flags += " --allow-root " + path
    if not re.fullmatch(r"https://[a-zA-Z0-9.-]+(:[0-9]{1,5})?", origin) or not 1 <= port <= 65535:
        raise ValueError("Use an HTTPS origin and a valid local admin port")
    return f"""[Unit]
Description=Station fleet agent
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=120
StartLimitBurst=5

[Service]
DynamicUser=yes
LoadCredential=admin:/etc/station-agent/admin
LoadCredential=membership:/etc/station-agent/membership
RuntimeDirectory=station-agent-private
RuntimeDirectoryMode=0700
StateDirectory=station-agent-rollout
StateDirectoryMode=0700
ExecStartPre=/usr/bin/install -m 0600 %d/membership %t/station-agent-private/membership
ExecStart=/usr/bin/python3 /usr/local/lib/station-agent/agent-runner.py {origin} --port {port} --state %t/station-agent-private/membership{flags}
Restart=on-failure
RestartSec=8
RestartPreventExitStatus=1
NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=strict
ProtectHome=yes
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6
UMask=0077

[Install]
WantedBy=multi-user.target
"""


def bootstrap(base, port):
    """Create an isolated Docker node from a local, administrator-owned transport profile."""
    profile = base / "transport.json"
    if not profile.is_file() or profile.is_symlink() or profile.stat().st_uid or profile.stat().st_mode & 0o077:
        sys.exit("Prepare root-only /etc/station-agent/transport.json and distribution TLS first.")
    config = json.loads(profile.read_text())
    image, node, role = (config[k] for k in ("image", "node", "role"))
    gateway, cookie = config["gateway"], config["cookie"]
    dist = int(config["port"])
    if (not re.fullmatch(r"[a-z0-9][a-z0-9./:_-]*@sha256:[a-f0-9]{64}", image)
            or not all(re.fullmatch(r"[A-Za-z0-9_-]+@[A-Za-z0-9][a-zA-Z0-9-]*", n) for n in (node, gateway))
            or role not in ("edge", "hybrid", "origin") or node == gateway
            or not re.fullmatch(r"[A-Za-z0-9_-]{20,255}", cookie) or not 1024 <= dist <= 65535):
        sys.exit("Check image digest, short node names, managed role, cookie and distribution port.")
    address = ipaddress.IPv4Address(config["address"])
    tls = base / "tls"
    for name in ("ca.pem", "node.key", "node.pem"):
        if not (tls / name).is_file():
            sys.exit("Missing distribution certificate or key")
    paths = config.get("media", [])
    if not isinstance(paths, list) or (role == "edge" and paths):
        sys.exit("Only origins and hybrids can have a media list.")
    roots = []
    mounts = []
    for index, path in enumerate(paths):
        if not Path(path).is_absolute() or not Path(path).is_dir() or "," in path or Path(path).resolve() == Path("/"):
            sys.exit("Check local media directories")
        target = f"/media/library-{index+1}"
        mounts.extend(["--mount", f"type=bind,src={path},dst={target},readonly"])
        roots.append(target)
    if (port == 8000 or node.split("@")[1] == gateway.split("@")[1]
            or (base / "admin").exists() or (base / "admin").is_symlink()):
        sys.exit("Check port, identities and existing installation")
    data = base / "node"
    data.mkdir()
    for name in ("log", "playlists"):
        folder = data / name
        folder.mkdir()
        os.chown(folder, 10001, 10001)
    source, admin = secrets.token_hex(32), secrets.token_hex(32)
    (base / "admin").write_text(admin)
    xml = data / "icecast.xml"
    xml.write_text(f"""<icecast>
  <authentication>
    <source-password>{source}</source-password><relay-password>{source}</relay-password>
    <admin-user>admin</admin-user><admin-password>{admin}</admin-password>
  </authentication>
  <listen-socket><port>8000</port><bind-address>0.0.0.0</bind-address></listen-socket>
  <paths><logdir>/opt/station/log</logdir></paths>
  <playlists><bind>0.0.0.0</bind><port>9101</port><dir>/var/lib/station/playlists</dir></playlists>
  <cluster><node>{gateway}</node></cluster>
</icecast>
""")
    os.chown(xml, 10001, 10001)
    env = data / "container.env"
    env.write_text(f"""STATION_NODE_NAME={node}
STATION_MANAGED_ROLE={role}
STATION_CLUSTER_COOKIE={cookie}
STATION_DIST_TLS_DIR=/opt/tls
STATION_DIST_PORT={dist}
ERL_AFLAGS=
ICE_CONFIG=/opt/station/icecast.xml
PLAYOUT_PASSWORD={source}
PLAYOUT_ADMIN_PASSWORD={admin}
PLAYOUT_URL=http://127.0.0.1:8000
PLAYOUT_SCAN_MS=5000
""")
    command = ["docker", "run", "-d", "--name", "station-device", "--restart", "unless-stopped",
               "--tmpfs", "/home/station:rw,nosuid,nodev,mode=0700,uid=10001,gid=10001,size=1m",
               "--hostname", node.split("@")[1], "--add-host", gateway.split("@")[1] + ":" + str(address),
               "--env-file", str(env), "-p", f"127.0.0.1:{port}:9101", "-p", "127.0.0.1:8000:8000",
               "-v", f"{tls}:/opt/tls:ro", "-v", f"{xml}:/opt/station/icecast.xml:ro",
               "-v", f"{data}/log:/opt/station/log", "-v", f"{data}/playlists:/var/lib/station/playlists",
               *mounts, image]
    (data / "run.json").write_text(json.dumps(command))
    subprocess.run(command, check=True)
    for _ in range(60):
        connection = http.client.HTTPConnection("127.0.0.1", port, timeout=1)
        try:
            connection.request("GET", "/network", headers={"Authorization": "Bearer " + admin})
            response = connection.getresponse()
            if response.status == 200:
                status = json.load(response)
                if (status["node"] == node and status["edge"]["role"] == role
                        and status["edge"]["mode"] == "isolated"):
                    return roots
                sys.exit("Check the container identity and managed mode.")
        except (OSError, http.client.HTTPException):
            pass
        finally:
            connection.close()
        time.sleep(1)
    sys.exit("Station failed to start. Check docker logs station-device before enrolling.")


def write_atomic(path, contents, mode):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as output:
        output.write(contents)
        output.flush()
        os.fchmod(output.fileno(), mode)
        os.fsync(output.fileno())
    os.replace(output.name, path)


def stage(root, source):
    # Only the administrator can add code. Console can select this exact
    # build or the previous build without any access to the installation.
    if not (root / "agent-runner.py").is_file():
        sys.exit("Install the supervised agent before staging an update")
    data = source.read_bytes()
    compile(data, "station-edge.py", "exec")
    target = hashlib.sha256(data).hexdigest()
    write_atomic(root / (target + ".py"), data, 0o644)
    write_atomic(root / "staged", target.encode(), 0o644)
    return target


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("origin")
    parser.add_argument("--port", default=9101, type=int)
    parser.add_argument("--apply", action="store_true")
    parser.add_argument("--manage", action="store_true")
    parser.add_argument("--connect", action="store_true", help="Bootstrap from local transport settings if needed")
    parser.add_argument("--allow-root", action="append", default=[])
    change = parser.add_mutually_exclusive_group()
    change.add_argument("--stage", action="store_true", help="Stage this package's agent for Fleet")
    change.add_argument("--adopt", action="store_true", help="Upgrade an existing installer unit, retaining membership")
    args = parser.parse_args()
    if (args.stage or args.adopt) and (not args.apply or args.connect):
        parser.error("Use --apply without --connect for existing installations")
    origin = args.origin.rstrip("/")
    service = unit(origin, args.port, args.manage, args.allow_root)
    if not args.apply:
        print(service)
        return
    if os.geteuid() or not Path("/run/systemd/system").is_dir():
        sys.exit("Run on the provisioned Linux host as root with systemd")
    os.umask(0o077)
    base = Path("/etc/station-agent")
    root = Path("/usr/local/lib/station-agent")
    system = Path("/etc/systemd/system/station-agent.service")
    admin = base / "admin"
    membership = base / "membership"
    agent = root / "agent.py"
    if (base.is_symlink() or not base.is_dir() or base.stat().st_uid or base.stat().st_mode & 0o022
            or root.is_symlink() or (root.exists() and (root.stat().st_uid or root.stat().st_mode & 0o022))):
        sys.exit("Use root-owned agent directories without group or public write access")
    source = Path(__file__).with_name("station-edge.py")
    runner = root / "agent-runner.py"
    if args.stage:
        print("Staged agent", stage(root, source))
        return
    if args.adopt:
        if (runner.exists() or runner.is_symlink() or not agent.is_file() or agent.is_symlink()
                or not system.is_file() or system.is_symlink() or not membership.is_file()
                or membership.is_symlink() or membership.stat().st_mode & 0o077 or membership.stat().st_uid
                or (base / "legacy.service").exists() or (base / "legacy.py").exists()
                or Path(str(system) + ".d").exists()):
            sys.exit("Check the legacy installation, backups and service overrides before adoption")
        old = next((line for line in system.read_text().splitlines() if line.startswith("ExecStart=")), "")
        expected = next(line for line in service.splitlines() if line.startswith("ExecStart="))
        if old != expected.replace("agent-runner.py", "agent.py").replace("%t/station-agent-private", "%d"):
            sys.exit("Preserve the exact origin, port, management flags and approved folders")
    elif any(x.exists() or x.is_symlink() for x in (membership, system, agent, runner)):
        sys.exit("Existing installation found. Preserve its credentials and upgrade separately.")
    if args.connect:
        if not admin.exists() and not admin.is_symlink():
            args.allow_root = bootstrap(base, args.port)
        elif args.manage and not args.allow_root:
            args.allow_root = input("Station-visible media folders (space separated, blank for read-only catalog): ").split()
        service = unit(origin, args.port, args.manage, args.allow_root)
    if not admin.is_file() or admin.is_symlink() or admin.stat().st_uid or admin.stat().st_mode & 0o077:
        sys.exit("Provide the local management password in root-only /etc/station-agent/admin")
    root.mkdir(mode=0o755, parents=True, exist_ok=True)
    root.chmod(0o755)
    runner_data = Path(__file__).with_name("agent-runner.py").read_bytes()
    if args.adopt:
        write_atomic(base / "legacy.service", system.read_bytes(), 0o600)
        write_atomic(base / "legacy.py", agent.read_bytes(), 0o600)
    else:
        subprocess.run(["/usr/bin/python3", source, origin, "--port", str(args.port),
                        "--state", membership, "--claim-only"], check=True,
                       env=dict(os.environ, CREDENTIALS_DIRECTORY=str(base)))
    write_atomic(agent, source.read_bytes(), 0o755)
    write_atomic(runner, runner_data, 0o755)
    write_atomic(system, service.encode(), 0o644)
    subprocess.run(["systemctl", "daemon-reload"], check=True)
    if args.adopt:
        subprocess.run(["systemctl", "restart", "station-agent.service"], check=True)
        print("Confirm the agent build and heartbeat in Fleet.")
        return
    subprocess.run(["systemctl", "enable", "--now", "station-agent.service"], check=True)
    print("Check the pending member and approve its role in Station Console.")


if __name__ == "__main__":
    main()
