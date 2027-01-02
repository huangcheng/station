#!/usr/bin/env python3
"""Enroll a provisioned Station release and run its agent under systemd."""
import argparse
import ipaddress
import json
import secrets
import http.client
import time
import os
from pathlib import Path
import re
import shutil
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
ExecStart=/usr/bin/python3 /usr/local/lib/station-agent/agent.py {origin} --port {port} --state %d/membership{flags}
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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("origin")
    parser.add_argument("--port", default=9101, type=int)
    parser.add_argument("--apply", action="store_true")
    parser.add_argument("--manage", action="store_true")
    parser.add_argument("--connect", action="store_true", help="Bootstrap from local transport settings if needed")
    parser.add_argument("--allow-root", action="append", default=[])
    args = parser.parse_args()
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
    if any(x.exists() or x.is_symlink() for x in (membership, system, agent)):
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
    source = Path(__file__).with_name("station-edge.py")
    subprocess.run(["/usr/bin/python3", source, origin, "--port", str(args.port),
                    "--state", membership, "--claim-only"], check=True,
                   env=dict(os.environ, CREDENTIALS_DIRECTORY=str(base)))
    shutil.copyfile(source, agent)
    agent.chmod(0o755)
    system.write_text(service)
    system.chmod(0o644)
    subprocess.run(["systemctl", "daemon-reload"], check=True)
    subprocess.run(["systemctl", "enable", "--now", "station-agent.service"], check=True)
    print("Check the pending member and approve its role in Station Console.")


if __name__ == "__main__":
    main()
