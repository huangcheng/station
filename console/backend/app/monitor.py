"""Server-side audio checks and bounded incident history. Never log probe URLs."""
import asyncio
import http.client
import json
import math
import smtplib
import ssl
import struct
import time
from email.message import EmailMessage
from urllib.parse import urlsplit

from fastapi import APIRouter, Depends, Request

from .auth import require_session
from .fleet import members, profiles

router = APIRouter()
DAY = 86400


def signal(pcm, threshold):
    if len(pcm) < 32000:
        return "Stalled"
    samples = struct.iter_unpack("<h", pcm[:len(pcm)//2*2])
    rms = math.sqrt(sum(x*x for (x,) in samples)/(len(pcm)//2))/32768
    return "Silence" if rms < 10 ** (threshold/20) else None


async def probe(url, threshold):
    if not url.startswith(("http://", "https://")):
        return "Invalid probe"
    try:
        child = await asyncio.create_subprocess_exec(
            "ffmpeg", "-nostdin", "-v", "error", "-protocol_whitelist", "tcp,tls,http,https",
            "-i", url, "-t", "3", "-vn", "-ac", "1", "-ar", "8000", "-f", "s16le", "-",
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL)
    except OSError:
        return "Decoder unavailable"
    try:
        pcm, _ = await asyncio.wait_for(child.communicate(), 12)
        return "Offline" if child.returncode else signal(pcm, threshold)
    except asyncio.TimeoutError:
        return "Stalled"
    finally:
        if child.returncode is None:
            try:
                child.kill()
            except ProcessLookupError:
                pass
            await child.wait()


def observe(db, values, now, threshold, muted):
    """One incident per uninterrupted failure, including across Console restarts."""
    events = []
    db.execute("DELETE FROM observations WHERE at<?", (now-7*DAY,))
    db.execute("DELETE FROM incidents WHERE closed IS NOT NULL AND closed<?", (now-90*DAY,))
    opened = {r["subject"]: dict(r) for r in db.execute("SELECT * FROM incidents WHERE closed IS NULL")}
    for subject in opened.keys() - values.keys():
        db.execute("UPDATE incidents SET closed=?,delivery='Retired' WHERE id=?", (now, opened[subject]["id"]))
    for subject, issue in values.items():
        db.execute("INSERT OR REPLACE INTO observations VALUES(?,?,?)", (subject, now, issue))
        old = opened.get(subject)
        if old and not issue:
            if old["delivery"] == "Maintenance":
                muted.add(subject)
            db.execute("UPDATE incidents SET closed=? WHERE id=?", (now, old["id"]))
            events.append({**old, "closed": now})
        elif old and issue and old["delivery"] == "Maintenance" and subject not in muted:
            events.append(old)
        elif not old and issue:
            recent = db.execute("SELECT at,issue FROM observations WHERE subject=? ORDER BY at DESC LIMIT ?",
                                (subject, threshold)).fetchall()
            if len(recent) == threshold and all(r["issue"] for r in recent):
                start = recent[-1]["at"]
                row = db.execute("INSERT INTO incidents(subject,issue,opened) VALUES(?,?,?)", (subject, issue, start))
                events.append(dict(id=row.lastrowid, subject=subject, issue=issue, opened=start, closed=None))
    for event in events:
        event["delivery"] = "Maintenance" if event["subject"] in muted else "Pending"
        db.execute("UPDATE incidents SET delivery=? WHERE id=?", (event["delivery"], event["id"]))
    return [e for e in events if e["delivery"] == "Pending"]


def email(settings, text):
    message = EmailMessage()
    message["Subject"] = "Station incident update"
    message["From"] = settings.smtp_user
    message["To"] = settings.alert_to
    message.set_content(text)
    with smtplib.SMTP_SSL(settings.smtp_host, 465, timeout=5, context=ssl.create_default_context()) as server:
        server.login(settings.smtp_user, settings.smtp_password)
        server.send_message(message)


async def deliver(settings, event):
    status = "Resolved" if event["closed"] else "Opened"
    text = f'{status} · {event["subject"]} · {event["issue"]}'
    results = []
    # Avoid instrumenting provider URLs that carry credentials.
    def send(url, body):
        target = urlsplit(url)
        if target.scheme != "https" or not target.hostname or target.username:
            raise ValueError()
        conn = http.client.HTTPSConnection(target.hostname, target.port, timeout=5)
        try:
            path = target.path or "/"
            if target.query:
                path += "?" + target.query
            conn.request("POST", path, json.dumps(body), {"Content-Type": "application/json"})
            if not 200 <= conn.getresponse().status < 300:
                raise ValueError()
        finally:
            conn.close()

    async def attempt(name, fn, *args):
        try:
            await asyncio.to_thread(fn, *args)
            results.append(name)
        except (ValueError, OSError, http.client.HTTPException, smtplib.SMTPException):
            results.append(name + " failed")
    if settings.webhook:
        await attempt("Webhook", send, settings.webhook, event)
    if settings.telegram_token and settings.telegram_chat:
        await attempt("Telegram", send, f"https://api.telegram.org/bot{settings.telegram_token}/sendMessage",
                      {"chat_id": settings.telegram_chat, "text": text})
    if settings.smtp_host and settings.alert_to:
        await attempt("Email", email, settings, text)
    return ", ".join(results) or "Console only"


async def check(state):
    settings = state.settings
    urls = settings.probes
    slots = asyncio.Semaphore(2)

    async def bounded(url):
        async with slots:
            return await probe(url, settings.silence_db)

    checks = await asyncio.gather(*(bounded(url) for url in urls.values()))
    now = int(time.time())
    values = {"Audio " + name: result for name, result in zip(urls, checks)}
    with state.store.transaction() as db:
        sample = db.execute("SELECT node,at FROM samples ORDER BY at DESC LIMIT 1").fetchone()
        if sample:
            values["Gateway"] = None if sample["node"] and now-sample["at"] < 90 else "Unavailable"
        muted = {"Node " + n for n, p in profiles(db).items() if p["maintenance_until"] > now}
        if state.route_network.get("node") and now - state.route_seen < 90:
            for p in state.route_network.get("peers", []):
                if p.get("configured"):
                    values["Node " + p["node"]] = None if p["connected"] else "Disconnected"
        for n, member in members(db, now).items():
            if member["phase"] in ("active", "draining"):
                expiry = (member["metrics"] or {}).get("cert_expires")
                values["Node " + n] = ("Missing heartbeat" if not member["mode"] else
                                       "Isolated" if member["mode"] == "isolated" else
                                       "Certificate expires within 14 days" if expiry and expiry < now+14*DAY else
                                       values.get("Node " + n))
        events = observe(db, values, now, settings.failures, muted)
    for event in events:
        result = await deliver(settings, event)
        with state.store.transaction() as db:
            db.execute("UPDATE incidents SET delivery=? WHERE id=?", (result, event["id"]))


async def watch(state):
    while True:
        await check(state)
        await asyncio.sleep(state.settings.poll_seconds)


def traffic(samples):
    """Only sum adjacent counter deltas with the same mount and owner."""
    previous = {}
    total = None
    for sample in samples:
        current = {(m["mount"], m["owner"]): m["bytes_sent"] for m in json.loads(sample[0])
                   if m.get("mount") and m.get("owner") and isinstance(m.get("bytes_sent"), int)}
        for key, value in current.items():
            if key in previous and value >= previous[key]:
                total = (total or 0) + value - previous[key]
        previous = current
    return total


def audience(samples):
    """Integrate adjacent 30s observations. Allow jitter, never bridge a missed poll."""
    covered = 0
    listener_seconds = 0
    for left, right in zip(samples, samples[1:]):
        elapsed = right["at"] - left["at"]
        if (0 < elapsed <= 45 and left["node"] and left["node"] == right["node"]
                and left["listeners"] is not None and right["listeners"] is not None):
            covered += elapsed
            listener_seconds += elapsed * (left["listeners"] + right["listeners"]) / 2
    return {"seconds": covered, "listener_hours": listener_seconds / 3600 if covered else None}


@router.get("/api/operations", dependencies=[Depends(require_session)])
def operations(request: Request):
    state = request.app.state
    settings = state.settings
    now = int(time.time())
    with state.store.transaction() as db:
        probes = [dict(r) for r in db.execute("""SELECT subject,max(at) AS at,issue FROM observations
            WHERE at>=? GROUP BY subject ORDER BY subject""", (now-2*settings.poll_seconds-30,))]
        incidents = [dict(r) for r in db.execute("SELECT * FROM incidents ORDER BY closed IS NULL DESC,id DESC LIMIT 100")]
        switches = [dict(r) for r in db.execute("SELECT * FROM switches ORDER BY id DESC LIMIT 50")]
        counts = db.execute("SELECT MAX(listeners),AVG(listeners),COUNT(listeners) FROM samples WHERE at>? AND at<=?",
                            (now-DAY, now)).fetchone()
        samples = db.execute("SELECT mounts,at,node,listeners FROM samples WHERE at>? AND at<=? ORDER BY at",
                             (now-DAY, now)).fetchall()
    return dict(bytes_sent=traffic(samples), audience=audience(samples),
                enabled=settings.database != ":memory:", checks=probes, incidents=incidents, switches=switches,
                peak=counts[0], average=counts[1], samples=counts[2], interval=settings.poll_seconds,
                failures=settings.failures, threshold=settings.silence_db)


@router.get("/api/availability")
def availability(request: Request):
    state = request.app.state
    now = int(time.time())
    with state.store.transaction() as db:
        # One aggregate per observation cycle. No internal names or details.
        rows = db.execute("""SELECT at,max(issue IS NOT NULL) AS bad FROM observations
            WHERE at>=? AND (subject='Gateway' OR subject LIKE 'Audio %') GROUP BY at ORDER BY at""",
                          (now-7*DAY,)).fetchall()
    days = []
    for i in reversed(range(7)):
        end = now-i*DAY
        interval = [r for r in rows if end-DAY < r["at"] <= end]
        days.append(dict(end=end, samples=len(interval),
                         healthy=sum(1-r["bad"] for r in interval) if interval else None))
    last = rows[-1] if rows else None
    stale = not last or now-last["at"] > 2*state.settings.poll_seconds+30
    return dict(status="Unknown" if stale else "Degraded" if last["bad"] else "Operational",
                at=last["at"] if last else None, days=days, probes=len(state.settings.probes))
