"""Снимок состояния для телефона: то, что нужно виджету и напоминаниям, когда сервер дома недоступен.

Лежит на Яндекс.Диске в зашифрованном виде (см. cloud.py). Один и тот же JSON отдаётся и
напрямую по /api/snapshot, чтобы приложение разбирало его одним кодом.
"""
from __future__ import annotations

from datetime import datetime, time, timedelta
from zoneinfo import ZoneInfo

from . import offline, changes, countdown, birthdays as bd, eventlists, ops, reminders, unusual, weather, widget
from .db import Database
from .events import EventService

VERSION = 2
HORIZON_DAYS = 7


def _compact(e: dict, writable: set[str]) -> dict:
    """Событие для офлайн-экрана телефона: без описаний, ссылок и родительского события поездки."""
    out = {k: e[k] for k in ("id", "uid", "title", "start", "end", "all_day", "location", "people", "recurring",
                             "escort", "escort_issue", "color", "absent", "calendars",
                             "tentative", "tentative_calendars", "tentative_busy", "tentative_remind", "tentative_free_people",
                             "tentative_muted_people") if k in e}
    sources = e.get("calendars") or []
    if (len(sources) == 1 and sources[0] in writable and e.get("revision") and e.get("uid")
            and not any(e.get(k) for k in ("private", "duty", "recurring", "birthday"))):
        out.update(calendar=sources[0], revision=e["revision"])
    if e.get("duty"):
        out["duty"] = {"role": e["duty"]["role"], "parent": e["duty"]["parent"]["id"]}
    return out


def build(events: EventService, db: Database, tz: ZoneInfo, now: datetime | None = None, weather_cfg: dict | None = None,
          *, can_write=None) -> dict:
    now = (now or datetime.now(tz)).astimezone(tz)
    start = datetime.combine(now.date(), time(0), tz)
    end = start + timedelta(days=HORIZON_DAYS + 1)
    evs = events.events(start, end)
    people = {p["id"]: p for p in db.list_people() if not p["hidden"]}
    soon = bd.upcoming(db.birthdays(), evs, start.date(), 14)[:2]
    shown = events.visible(evs)   # поездки отдельными событиями — только если включено; напоминания берут полный список
    wid_events = [e for e in shown if datetime.fromisoformat(e["start"][:10]).date() < start.date() + timedelta(days=3)]
    calendars = [c for c in db.list_calendars() if not c["hidden"]]
    writable = {c["key"] for c in calendars if can_write and not c["private"] and can_write(c["key"])}
    return {
        "offline_scope": offline.scope(db),
        "v": VERSION,
        "range_start": start.isoformat(),
        "range_end": end.isoformat(),
        "generated": now.isoformat(timespec="seconds"),
        "widget": widget.build(wid_events, people, tz, now, 3, None, soon,
                               [c for c in countdown.upcoming(events, db, tz, now.date()) if 0 <= c["days"] <= 90][:1]),
        # lead=None: «за сколько минут» и «чьи поездки» выбирает каждый телефон сам
        "reminders": reminders.build(evs, db.birthdays(), now, tz, None, None, HORIZON_DAYS,
                                    reminders.load_rules(db), reminders.load_allday(db),
                                    [i for l in db.lists() for i in l["items"]], db.sync_status(),
                                    names={pid: p["name"] for pid, p in people.items()},
                                    morning=reminders.load_morning(db), weather=weather.cached(weather_cfg or {}),
                                    event_lists=eventlists.todo_texts(db, evs, now), change_items=changes.reminders(db, now, None),
                                    unusual=unusual.mondays(events, now.date(), HORIZON_DAYS, tz, list(people.values()))),
        # --- для офлайн-экрана и команд с телефона (этап 2) ---
        "people": [{k: p.get(k) for k in ("id", "name", "color", "emoji", "needs_escort", "keywords")} for p in people.values()],
        "calendars": [{"key": c["key"], "name": c["name"], "writable": c["key"] in writable} for c in calendars],
        "events": [_compact(e, writable) for e in shown],
        "lists": db.lists(),
        "applied": ops.applied_ids(db)[-300:],
    }
