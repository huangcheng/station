"""Local wall-clock schedule shared by the timer and console."""
import datetime as dt
import re
from zoneinfo import ZoneInfo

DAYS = ("mon", "tue", "wed", "thu", "fri", "sat", "sun")


def validate_slots(slots):
    if not isinstance(slots, list) or not slots or len(slots) > 1440:
        raise ValueError("Each day needs at least one slot")
    seen = set()
    for slot in slots:
        start = slot["start"]
        if not re.fullmatch(r"(?:[01][0-9]|2[0-3]):[0-5][0-9]", start) or start in seen:
            raise ValueError("Use unique HH:MM start times")
        seen.add(start)
        if not isinstance(slot.get("label", ""), str) or len(slot.get("label", "")) > 100:
            raise ValueError("Invalid program label")
        entries = slot["entries"]
        if not isinstance(entries, list) or not entries or any(
            entry["type"] not in ("artist", "album", "genre", "folder", "track")
            or not isinstance(entry["value"], str) or not entry["value"].strip()
            for entry in entries
        ):
            raise ValueError("Every slot needs valid selectors")


def current(schedule, instant):
    name = schedule["playlist"]
    if not isinstance(name, str) or not re.fullmatch("[a-z0-9-]{1,32}", name):
        raise ValueError("Invalid playlist name")
    local = instant.astimezone(ZoneInfo(schedule["timezone"]))
    validate_slots(schedule["daily"])
    weekly = schedule.get("weekly", {})
    if not isinstance(weekly, dict) or not set(weekly).issubset(DAYS):
        raise ValueError("Use weekday names mon to sun")
    for slots in weekly.values():
        validate_slots(slots)

    def slots(day):
        return weekly.get(DAYS[day], schedule["daily"])

    candidates = [slot for slot in slots(local.weekday()) if slot["start"] <= local.strftime("%H:%M")]
    active = max(candidates or slots(local.weekday() - 1), key=lambda s: s["start"])
    return name, active["start"], active["entries"]


def guide(schedule, instant):
    local = instant.astimezone(ZoneInfo(schedule["timezone"]))
    slots = schedule.get("weekly", {}).get(DAYS[local.weekday()], schedule["daily"])
    return {"timezone": schedule["timezone"], "date": local.date().isoformat(),
            "programs": [{"start": s["start"], "label": s.get("label") or "Scheduled program"}
                         for s in sorted(slots, key=lambda s: s["start"])]}
