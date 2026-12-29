#!/usr/bin/env python3
"""Exercise two disposable Station nodes on separate Docker hosts over Tailscale.

Both SSH hosts must have the same release image, including ffmpeg and curl.
Only the distribution ports are published, on the hosts' Tailscale addresses.
The live station stack, its library and its credentials are never used.
"""
import argparse
import ipaddress
import json
import secrets
import shlex
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def remote(host, script):
    return subprocess.run(["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10",
                           "--", host, "bash -se"], input=script.encode(),
                          stdout=subprocess.PIPE, check=True).stdout


def address(host):
    ip = ipaddress.ip_address(remote(host, "tailscale ip -4").decode().strip())
    if ip not in ipaddress.ip_network("100.64.0.0/10"):
        raise ValueError("Expected a Tailscale IPv4 address")
    return str(ip)


def start(host, image, name, own, peer, cookie, password, port, origin):
    local, other = ("origin", "edge") if origin else ("edge", "origin")
    fallback = ("<mount><mount-name>/live</mount-name><fallback-mount>/standby</fallback-mount></mount>"
                if origin else "")
    config = f"""<icecast>
    <hostname>radio.example.com</hostname>
    <authentication>
        <source-password>{password}</source-password>
        <relay-password>{password}</relay-password>
        <admin-user>admin</admin-user><admin-password>{password}</admin-password>
    </authentication>
    <listen-socket><port>8000</port><bind-address>127.0.0.1</bind-address></listen-socket>
    <paths><logdir>/tmp</logdir><webroot>/tmp</webroot><adminroot>/tmp</adminroot></paths>
    <logging><accesslog>access.log</accesslog><errorlog>error.log</errorlog><loglevel>3</loglevel></logging>
    {fallback}
    <cluster><node>{other}@{other}</node></cluster>
</icecast>"""
    # Pass temporary credentials on stdin. Restarting the origin recreates
    # its config and cookie inside tmpfs. No production volumes are mounted.
    entry = """umask 077
printf '%s' "$TEST_CONFIG" > /tmp/icecast.xml
unset TEST_CONFIG
exec /opt/station/entrypoint.sh /opt/station/bin/station foreground"""
    remote(host, f"""export STATION_CLUSTER_COOKIE={cookie}
export TEST_CONFIG={shlex.quote(config)}
docker run -d --pull=never --name {name} --hostname {local} --init --read-only \
  --label station.test={name} --cap-drop ALL --security-opt no-new-privileges \
  --tmpfs /home/station:mode=0700,uid=10001,gid=10001 --tmpfs /tmp:mode=1777,size=64m \
  --add-host {other}:{peer} -p {own}:{port}:{port} -p {own}:{port+1}:{port+1} \
  -e STATION_NODE_NAME={local}@{local} -e STATION_CLUSTER_COOKIE -e TEST_CONFIG \
  -e ICE_CONFIG=/tmp/icecast.xml -e ERL_EPMD_PORT={port} \
  -e 'ERL_AFLAGS=+S 2:2 -kernel inet_dist_listen_min {port+1} inet_dist_listen_max {port+1}' \
  --entrypoint sh {shlex.quote(image)} -ec {shlex.quote(entry)}
""")


def broadcast(host, name, mount, hz):
    remote(host, f"""docker exec -i {name} sh -se <<'READY'
for i in $(seq 1 40); do
  if curl -fsS --max-time 1 http://127.0.0.1:8000/status-json.xsl >/dev/null 2>&1; then exit 0; fi
  sleep 0.5
done
exit 1
READY
docker exec -d {name} sh -ec 'pw=$(sed -n "s/.*<source-password>\\([^<]*\\).*/\\1/p" /tmp/icecast.xml)
exec ffmpeg -v error -re -f lavfi -i sine=frequency={hz}:duration=240 \
  -c:a libmp3lame -b:a 128k -content_type audio/mpeg -ice_name Tone{hz} \
  -f mp3 "icecast://source:$pw@127.0.0.1:8000/{mount}" 2>/tmp/encoder.log'
""")


def expect(host, name, mounts, listener=None):
    raw = remote(host, f"""python3 - {name} {shlex.quote(','.join(mounts))} {shlex.quote(listener or '')} <<'CHECK'
import sys, json, subprocess, time
for _ in range(30):
    data = subprocess.check_output(["docker", "exec", sys.argv[1], "curl", "-fsS", "--max-time", "3",
                                    "http://127.0.0.1:8000/status-json.xsl"])
    sources = json.loads(data)["icestats"]["source"] or []
    rows = sources if isinstance(sources, list) else [sources]
    result = {{s["mount"]: [s.get("server_name"), s["listeners"]] for s in rows}}
    if set(result) == set(sys.argv[2].split(",")) and (not sys.argv[3] or result[sys.argv[3]][1] == 1):
        break
    time.sleep(0.5)
print(json.dumps(result))
CHECK
""")
    rows = json.loads(raw)
    print(host, rows, flush=True)
    if set(rows) != set(mounts) or (listener and rows[listener][1] != 1):
        raise RuntimeError("Missing mount or listener count")
    if "/live" in rows and rows["/live"][0] != "Tone440":
        raise RuntimeError("Missing remote source metadata")


def capture(host, name, path, *tones):
    audio = remote(host, f"docker exec {name} cat /tmp/{path}.mp3")
    with tempfile.TemporaryDirectory() as folder:
        clip = Path(folder) / "listener.mp3"
        clip.write_bytes(audio)
        subprocess.run([sys.executable, str(Path(__file__).with_name("check-tone.py")),
                        str(clip), *map(str, tones)], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("origin")
    parser.add_argument("edge")
    parser.add_argument("image")
    parser.add_argument("--port", type=int, default=24860)
    args = parser.parse_args()
    a, b = args.origin, args.edge
    first, second = address(a), address(b)
    if first == second or not 1024 <= args.port <= 65534:
        parser.error("Expected different hosts and two usable ports")
    inspect = "docker image inspect --format '{{.Id}}' -- " + shlex.quote(args.image)
    if remote(a, inspect) != remote(b, inspect):
        parser.error("Image IDs differ")
    name = "station-check-" + secrets.token_hex(5)
    cookie, password = secrets.token_hex(32), secrets.token_hex(20)
    print("Test containers", name, flush=True)
    both = ["/live", "/standby"]
    try:
        start(a, args.image, name, first, second, cookie, password, args.port, True)
        start(b, args.image, name, second, first, cookie, password, args.port, False)
        broadcast(a, name, "live", 440)
        broadcast(b, name, "standby", 880)
        expect(b, name, both)
        expect(a, name, both)
        remote(b, f"docker exec -d {name} curl -fsS --max-time 100 -o /tmp/session.mp3 http://127.0.0.1:8000/live")
        expect(a, name, both, "/live")
        expect(b, name, both, "/live")
        time.sleep(2)
        print("Stopping isolated origin", flush=True)
        remote(a, f"docker stop -t 8 {name}")
        expect(b, name, ["/standby"], "/standby")
        time.sleep(3)
        capture(b, name, "session", 440, 880)
        remote(a, f"docker start {name}")
        broadcast(a, name, "live", 440)
        expect(b, name, both)
        remote(b, f"docker exec {name} curl -fs --max-time 4 -o /tmp/rejoin.mp3 http://127.0.0.1:8000/live || test $? = 28")
        capture(b, name, "rejoin", 440)
        print("Cross-host audio, fallback and rejoin passed", flush=True)
    finally:
        for host in (a, b):
            try:
                remote(host, f"""if docker ps -aq --filter label=station.test={name} | grep -q .; then
    docker rm -f {name} >/dev/null
fi""")
            except subprocess.CalledProcessError:
                print(f"Check cleanup of {name} on {host}", file=sys.stderr)


if __name__ == "__main__":
    main()
