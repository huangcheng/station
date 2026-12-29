#!/usr/bin/env python3
"""Enroll a provisioned Station release and run its agent under systemd."""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys


def unit(origin, port):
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
ExecStart=/usr/bin/python3 /usr/local/lib/station-agent/agent.py {origin} --port {port} --state %d/membership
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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("origin")
    parser.add_argument("--port", default=9101, type=int)
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args()
    origin = args.origin.rstrip("/")
    service = unit(origin, args.port)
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
    if any(x.exists() for x in (membership, system, agent)):
        sys.exit("Existing installation found. Preserve its credentials and upgrade separately.")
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
