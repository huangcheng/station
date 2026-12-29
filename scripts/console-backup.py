#!/usr/bin/env python3
"""Copy a live console database or restore it into a fresh, unoccupied path."""
import argparse
import os
from pathlib import Path
import sqlite3
import tempfile
from contextlib import closing


def copy(source, target):
    with tempfile.NamedTemporaryFile(dir=target.parent) as staging:
        with closing(sqlite3.connect(source.resolve().as_uri() + "?mode=ro", uri=True)) as src:
            with closing(sqlite3.connect(staging.name)) as dst:
                src.backup(dst)
                if dst.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
                    raise ValueError("Integrity check failed")
                tables = {row[0] for row in dst.execute("SELECT name FROM sqlite_master WHERE type='table'")}
                if not {"program", "changes", "samples", "revoked"}.issubset(tables):
                    raise ValueError("Missing console tables")
        os.link(staging.name, target)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("target", type=Path)
    args = parser.parse_args()
    copy(args.source, args.target)
