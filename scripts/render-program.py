#!/usr/bin/env python3
"""Prepare one scheduled FLAC program from local recordings and station IDs."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile


def render(recordings, output, seconds, title):
    if not 0.1 <= seconds <= 15 or len(recordings) < 2:
        raise ValueError("Choose at least two recordings and a 0.1–15 second crossfade")
    if output.suffix.lower() != ".flac":
        raise ValueError("Use a new .flac output file")
    command = ["ffmpeg", "-nostdin", "-v", "error"]
    filters = []
    for i, file in enumerate(recordings):
        if not file.is_file():
            raise ValueError("Choose local recordings")
        source = str(file.resolve())
        duration = float(subprocess.check_output([
            "ffprobe", "-v", "error", "-protocol_whitelist", "file", "-show_entries", "format=duration",
            "-of", "default=nw=1:nk=1", source]))
        if duration <= seconds * 2:
            raise ValueError("Each recording must be longer than two crossfades")
        command.extend(["-protocol_whitelist", "file", "-i", source])
        filters.append(f"[{i}:a:0]loudnorm=I=-16:TP=-2:LRA=11,aresample=48000,"
                       f"aformat=channel_layouts=stereo[a{i}]")
    prev = "a0"
    for i in range(1, len(recordings)):
        filters.append(f"[{prev}][a{i}]acrossfade=d={seconds}:c1=tri:c2=tri[m{i}]")
        prev = f"m{i}"
    with tempfile.NamedTemporaryFile(dir=output.parent, suffix=".part") as stage:
        subprocess.run([*command, "-filter_complex", ";".join(filters), "-map", f"[{prev}]",
                        "-map_metadata", "-1", "-metadata", "title=" + title,
                        "-c:a", "flac", "-f", "flac", "-y", stage.name], check=True)
        os.chmod(stage.name, 0o644)
        os.link(stage.name, output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("recordings", type=Path, nargs="+")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--title", required=True)
    parser.add_argument("--fade", type=float, default=2)
    args = parser.parse_args()
    render(args.recordings, args.output, args.fade, args.title)
