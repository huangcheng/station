"""Publish complete PCM WAV files to an explicitly configured scan directory."""
import hashlib
import os
from pathlib import Path
import shutil
import tempfile
import wave

from fastapi import APIRouter, HTTPException, Request
from starlette.concurrency import run_in_threadpool

from .auth import Session

router = APIRouter(dependencies=[Session], prefix="/api")

LIMIT = 128 * 1024 * 1024


@router.get("/imports")
def capacity(request: Request):
    root = request.app.state.settings.import_dir
    if not root:
        return {"enabled": False}
    try:
        disk = shutil.disk_usage(root)
        return {"enabled": True, "available": disk.free, "capacity": disk.total, "limit": LIMIT}
    except OSError:
        raise HTTPException(503, "Import storage unavailable")


def publish(staging, root):
    digest = hashlib.sha256()
    try:
        with wave.open(staging, "rb") as audio:
            width, channels, rate = audio.getsampwidth(), audio.getnchannels(), audio.getframerate()
            if channels not in (1, 2) or not 8000 <= rate <= 192000 or not audio.getnframes():
                raise HTTPException(422, "Expected mono or stereo PCM audio")
            digest.update(f"{width}:{channels}:{rate}:".encode())
            size = 0
            while block := audio.readframes(32768):
                digest.update(block)
                size += len(block)
            if size != audio.getnframes() * width * channels:
                raise HTTPException(422, "Incomplete audio")
    except (wave.Error, EOFError, ValueError):
        raise HTTPException(422, "Expected PCM WAV audio")
    name = digest.hexdigest() + ".wav"
    os.chmod(staging, 0o644)
    try:
        os.link(staging, root / name)
    except FileExistsError:
        raise HTTPException(409, "Identical audio already imported")
    return {"name": name}


@router.post("/imports", status_code=201)
async def upload(request: Request):
    directory = request.app.state.settings.import_dir
    if not directory:
        raise HTTPException(409, "Imports disabled")
    if request.headers.get("content-type") != "audio/wav":
        raise HTTPException(415, "Send a WAV file")
    root = Path(directory)
    try:
        with tempfile.NamedTemporaryFile(dir=root, suffix=".part") as staging:
            async for chunk in request.stream():
                if staging.tell() + len(chunk) > LIMIT:
                    raise HTTPException(413, "File exceeds 128 MiB")
                await run_in_threadpool(staging.write, chunk)
            staging.flush()
            return await run_in_threadpool(publish, staging.name, root)
    except OSError:
        raise HTTPException(503, "Import storage unavailable")
