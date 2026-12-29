#!/usr/bin/env python3
"""Validate a pre-issued distribution certificate and switch a versioned TLS directory."""
import argparse
import os
from pathlib import Path
import ssl
import subprocess
import tempfile


def select(root, release, hostname, apply=False):
    root = root.resolve(strict=True)
    new = (root / release).resolve(strict=True)
    link = root / "current"
    if new.parent != root or release != new.name or not link.is_symlink():
        raise ValueError("Use sibling version directories and an existing current symlink")
    old = link.resolve(strict=True)
    if old.parent != root or old == new:
        raise ValueError("Choose a different version within the TLS directory")
    ca, cert, key = [new / filename for filename in ("ca.pem", "node.pem", "node.key")]
    if any(p.is_symlink() or not p.is_file() for p in (ca, cert, key)):
        raise ValueError("Each version must contain three regular files")
    if key.stat().st_mode & 0o077:
        raise ValueError("The node key must be private to the service account")
    if ca.read_bytes() != (old/"ca.pem").read_bytes():
        raise ValueError("Changing CA trust requires a coordinated rollout")
    # OpenSSL checks key correspondence and both uses, without printing key data.
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(cert, key, password="")
    for purpose in ("sslserver", "sslclient"):
        subprocess.run(["openssl", "verify", "-purpose", purpose, "-CAfile", ca,
                        "-verify_hostname", hostname, cert], check=True, capture_output=True)
    print("Validated", new.name, "for", hostname, "previous version", old.name)
    if apply:
        with tempfile.TemporaryDirectory(dir=root) as stage:
            pending = Path(stage)/"next"
            pending.symlink_to(new.name)
            if link.resolve() != old:
                raise ValueError("Active version changed")
            os.replace(pending, link)
        print("Restart the drained service and verify the peer link.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("release")
    parser.add_argument("hostname")
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args()
    select(args.root, args.release, args.hostname, args.apply)
