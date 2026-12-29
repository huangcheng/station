#!/usr/bin/env python3
"""Check and roll out pre-staged Compose images sequentially using SSH aliases."""
import argparse
import json
from pathlib import Path
import re
import shlex
import subprocess
import sys


def validate(node):
    patterns = {
        "host": r"[a-zA-Z0-9][a-zA-Z0-9._-]*",
        "directory": r"/[a-zA-Z0-9._/-]+",
        "service": r"[a-zA-Z0-9][a-zA-Z0-9_-]*",
        "compose": r"[a-zA-Z0-9_-][a-zA-Z0-9_.-]*\.ya?ml",
        "image": r"[a-zA-Z0-9][a-zA-Z0-9:._/-]*@sha256:[0-9a-f]{64}",
    }
    for key, pattern in patterns.items():
        if not re.fullmatch(pattern, node[key]) or ".." in node[key].split("/"):
            raise ValueError("Invalid " + key)


def ssh(node, command):
    # Only fixed Compose commands, with validated/quoted inventory values.
    result = subprocess.run(["ssh", "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8",
                             node["host"], "cd " + shlex.quote(node["directory"]) + " && " + command],
                            text=True, capture_output=True, timeout=120)
    if result.returncode:
        raise RuntimeError("Host command failed on " + node["host"] + " (see host logs)")
    return result.stdout.strip()


def deploy(node, apply, run=ssh):
    validate(node)
    service = node["service"]
    compose = "docker compose -f " + node["compose"]
    overlay = "station-" + service + ".image.json"
    target = node["image"]

    def inspect():
        cid = run(node, compose + " ps -q " + service)
        if not re.fullmatch("[0-9a-f]{12,64}", cid):
            raise RuntimeError("Expected one running service")
        result = run(node, "docker inspect --format '{{.Image}} {{.State.Health.Status}}' " + cid)
        image, health = result.split()
        if health != "healthy" or not re.fullmatch("sha256:[0-9a-f]{64}", image):
            raise RuntimeError("Service needs a passing health check")
        return image

    def switch(image, expected):
        body = json.dumps({"services": {service: {"image": image}}})
        staged = overlay + ".next"
        run(node, "umask 077 && printf '%s' " + shlex.quote(body) + " > " + staged +
            " && " + compose + " -f " + staged +
            " up -d --wait --wait-timeout 75 --no-deps --no-build --pull never " + service)
        if inspect() != expected:
            raise RuntimeError("Image changed during deployment")
        run(node, "mv " + staged + " " + overlay)

    previous = inspect()
    expected = run(node, "docker image inspect --format '{{.Id}}' " + target)
    if not re.fullmatch("sha256:[0-9a-f]{64}", expected):
        raise RuntimeError("Stage the image on the host first")
    print(node["host"], service, previous, "->", expected, flush=True)
    if not apply or previous == expected:
        return
    if not node.get("maintenance_confirmed") is True:
        raise ValueError("Drain traffic and set maintenance_confirmed for this run")
    # Keep a locally addressable fallback even if the old tag is reused.
    rollback = "station-rollback/" + service.lower() + ":" + previous.split(":")[1]
    run(node, "docker image tag " + previous + " " + rollback)
    try:
        switch(target, expected)
    except (RuntimeError, ValueError, subprocess.SubprocessError, KeyboardInterrupt):
        print("Restoring previous image", file=sys.stderr)
        switch(rollback, previous)
        raise


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("inventory", type=Path)
    action = p.add_mutually_exclusive_group()
    action.add_argument("--check", action="store_true", help="Read host health and image IDs")
    action.add_argument("--apply", action="store_true", help="Replace one service at a time")
    args = p.parse_args()
    nodes = json.loads(args.inventory.read_text())
    if not nodes:
        raise ValueError("Empty inventory")
    for node in nodes:
        validate(node)
        if args.apply and node.get("maintenance_confirmed") is not True:
            raise ValueError("Confirm traffic was moved off each target")
        print(node["host"], node["service"], node["image"])
    if args.check or args.apply:
        for node in nodes:
            deploy(node, False)
    if args.apply:
        for node in nodes:
            deploy(node, True)


if __name__ == "__main__":
    main()
