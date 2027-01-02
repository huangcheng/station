"""Local wall-clock schedule shared by the timer and console."""
import datetime as dt
import re
from bisect import bisect_right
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
        if "order" in slot and slot["order"] not in ("sorted", "shuffle"):
            raise ValueError("Choose sorted or shuffle")
        if not isinstance(slot.get("label", ""), str) or len(slot.get("label", "")) > 100:
            raise ValueError("Invalid program label")
        entries = slot["entries"]
        if not isinstance(entries, list) or not entries or any(
            entry["type"] not in ("artist", "album", "genre", "folder", "track")
            or not isinstance(entry["value"], str) or not entry["value"].strip()
            for entry in entries
        ):
            raise ValueError("Every slot needs valid selectors")


def compile_week(schedule):
    name = schedule["playlist"]
    if not isinstance(name, str) or not re.fullmatch("[a-z0-9-]{1,32}", name):
        raise ValueError("Invalid playlist name")
    zone = ZoneInfo(schedule["timezone"])
    validate_slots(schedule["daily"])
    weekly = schedule.get("weekly", {})
    if not isinstance(weekly, dict) or not set(weekly).issubset(DAYS):
        raise ValueError("Use weekday names mon to sun")
    for slots in weekly.values():
        validate_slots(slots)

    week = [sorted(weekly.get(day, schedule["daily"]), key=lambda s: s["start"]) for day in DAYS]
    return zone, week


def active_slot(week, local):
    day = local.weekday()
    index = bisect_right(week[day], local.strftime("%H:%M"), key=lambda s: s["start"])
    if index:
        return local.date(), week[day][index - 1]
    return local.date() - dt.timedelta(days=1), week[day - 1][-1]


def selection(schedule, instant):
    zone, week = compile_week(schedule)
    return schedule["playlist"], active_slot(week, instant.astimezone(zone))[1]


def current(schedule, instant):
    name, active = selection(schedule, instant)
    return name, active["start"], active["entries"]


def timeline(schedule, instant):
    """Walk real minutes through both clock changes using the scheduler's own selection."""
    zone, week = compile_week(schedule)
    first = instant.astimezone(dt.timezone.utc).replace(second=0, microsecond=0)
    previous = None
    for offset in range(1440):
        local = (first + dt.timedelta(minutes=offset)).astimezone(zone)
        date, slot = active_slot(week, local)
        key = date, slot["start"]
        if key != previous:
            yield local, slot
            previous = key


def guide(schedule, instant):
    local = instant.astimezone(ZoneInfo(schedule["timezone"]))
    slots = schedule.get("weekly", {}).get(DAYS[local.weekday()], schedule["daily"])
    programs = []
    for slot in sorted(slots, key=lambda s: s["start"]):
        wall = dt.datetime.combine(local.date(), dt.time.fromisoformat(slot["start"]))
        start = wall.replace(tzinfo=local.tzinfo)
        # A missing hour has no calendar instant. In a repeated hour use the
        # first occurrence until it passes, then the second if still upcoming.
        if start.timestamp() < instant.timestamp():
            start = start.replace(fold=1)
        item = {"start": slot["start"], "label": slot.get("label") or "Scheduled program"}
        if dt.datetime.fromtimestamp(start.timestamp(), local.tzinfo).replace(tzinfo=None) == wall:
            item["at"] = int(start.timestamp())
        programs.append(item)
    return {"timezone": schedule["timezone"], "date": local.date().isoformat(), "programs": programs}
