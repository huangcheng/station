#!/usr/bin/env python3
"""Publish a consistent copy to a new directory on a shared media volume."""
import argparse
import hashlib
import json
from pathlib import Path
import os
import shutil
import tempfile


def digest(file):
    with file.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def publish(source, destination, apply=False):
    source, destination = source.resolve(strict=True), destination.resolve()
    if not source.is_dir() or destination.is_relative_to(source) or destination.exists():
        raise ValueError("Use a separate, new destination")
    files = []
    for file in sorted(source.rglob("*")):
        if file.is_symlink():
            raise ValueError("Use regular media files only")
        if file.is_file() and file.suffix.lower() in {".flac", ".wav", ".mp3", ".ogg", ".m4a", ".opus", ".zip"}:
            files.append((file, file.stat().st_size))
    if not files:
        raise ValueError("No media to publish")
    size = sum(length for _, length in files)
    if shutil.disk_usage(destination.parent).free < size:
        raise ValueError("Insufficient destination capacity")
    print(len(files), "media files,", size, "bytes")
    if not apply:
        return
    with tempfile.TemporaryDirectory(dir=destination.parent) as stage:
        root = Path(stage) / "media"
        manifest = {}
        for file, length in files:
            rel = file.relative_to(source)
            target = root / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(file, target)
            if target.stat().st_size != length or digest(file) != digest(target):
                raise ValueError("Media changed during publication")
            manifest[str(rel)] = digest(target)
        (root / ".station-manifest.json").write_text(json.dumps(manifest, sort_keys=True))
        if destination.exists():
            raise FileExistsError(destination)
        os.rename(root, destination)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args()
    publish(args.source, args.destination, args.apply)
