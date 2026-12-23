"""Чтение календаря и семейные данные: конфиг, события, праздники, люди, поездки, шаблоны, дни рождения, поиск, свободное время."""
from __future__ import annotations

from datetime import date, datetime, time, timedelta

from fastapi import HTTPException
from pydantic import BaseModel
from typing import Annotated

from .. import __version__
from ..events import UNASSIGNED, visible_in_calendars
from ..freetime import find_free
from .. import absences, birthdays as bd, escorts, recent, school, stats, unusual, widget
from fastapi import APIRouter, Query

from .. import core, outlook

router = APIRouter()
CalendarExclusions = Annotated[list[str] | None, Query()]


@router.get("/api/config")
def get_config():
    people = core.db.list_people()
    cals = core.db.list_calendars()
    for cal in cals:
        if outlook.supported(core.db, cal):
            cal["outlook"] = outlook.options(core.db, cal["key"])
    denied = core.write_denied()
    known = {p["id"] for p in people}
    if any(not (set(c["people"]) & known) for c in cals if not c["hidden"]):
        people = people + [{"id": UNASSIGNED, "name": "Без владельца", "color": "#8a94a6",
                            "emoji": "", "sort": 999, "hidden": 0, "keywords": ""}]
    return {
        "title": core.settings.title,
        "timezone": core.settings.timezone,
        "version": __version__,
        "people": people,
        "calendars": [{**c, "writable": core._writable(c["key"]),
                       **({"write_denied": True} if c["key"] in denied else {})} for c in cals],
        "weather": core.settings.weather,
        "pin_enabled": bool(core.settings.pin),
        "accounts": core.engine.accounts(),
        "escort": core.events.escort_settings(),
        "shared_color": core.events.shared_color(),
    }


@router.get("/api/holidays")
def get_holidays(start: str, end: str):
    a, z = date.fromisoformat(start[:10]), date.fromisoformat(end[:10])
    return school.merge(core.db, core.holidays.between(a, z), a, z)


class SchoolIn(BaseModel):
    breaks: list[dict] | None = None
    hide: bool | None = None
    hide_words: str | None = None


@router.get("/api/school")
def get_school():
    return {"breaks": school.load(core.db), **school.settings(core.db)}


@router.put("/api/school")
def put_school(body: SchoolIn):
    if body.breaks is not None:
        school.save(core.db, body.breaks)
    school.save_settings(core.db, body.hide, body.hide_words)
    core.events.invalidate()   # школьные события скрываются/возвращаются сразу
    return {"breaks": school.load(core.db), **school.settings(core.db)}


class AbsencesIn(BaseModel):
    items: list[dict]


@router.get("/api/absences")
def get_absences():
    return {"items": absences.load(core.db)}


@router.put("/api/absences")
def put_absences(body: AbsencesIn):
    known = {p["id"] for p in core.db.list_people()}
    items = absences.prune(absences.clean(body.items, known), core._today_start().date())
    out = absences.save(core.db, items, known)
    core.events.invalidate()   # события и поездки пересчитываются сразу
    return {"items": out}


@router.get("/api/recent-events")
def recent_events():
    """Частые и недавние события — плашки в «+» (форма откроется уже заполненной)."""
    day = core._today_start()
    writable = {c["key"] for c in core.db.list_calendars() if not c["hidden"] and core._writable(c["key"])}
    if not writable:
        return {"items": []}
    evs = core.events.events(day - timedelta(days=45), day + timedelta(days=31))
    return {"items": recent.build(evs, writable, datetime.now())}


@router.get("/api/stats")
def get_stats(start: str, end: str):
    s, e = core._parse_dt(start), core._parse_dt(end)
    if e <= s or (e - s) > timedelta(days=400):
        raise HTTPException(400, "Некорректный диапазон")
    people = [p for p in core.db.list_people()]
    return stats.build(core.events.events(s, e), people, s, e)


class PersonIn(BaseModel):
    id: str
    name: str
    color: str = "#6b7280"
    emoji: str = ""
    sort: int = 0
    hidden: bool = False
    keywords: str = ""  # слова автопривязки через запятую
    needs_escort: bool = False  # ребёнок: его отвозят и забирают


@router.get("/api/people")
def list_people():
    return core.db.list_people()


@router.get("/api/person/{person_id}")
def get_person(person_id: str, exclude_calendar: CalendarExclusions = None):
    from .. import person as person_mod
    p = next((x for x in core.db.list_people() if x["id"] == person_id), None)
    if not p:
        raise HTTPException(404, "Человек не найден")
    return person_mod.build(p, core.events, core.db.lists(), {x["id"]: x for x in core.db.list_people()}, core.tz,
                            excluded=set(exclude_calendar or ()))


@router.put("/api/people/{person_id}")
def put_person(person_id: str, body: PersonIn):
    if person_id != body.id or person_id == UNASSIGNED:
        raise HTTPException(400, "Некорректный id")
    core.db.upsert_person(body.model_dump())
    core.events.invalidate()
    return {"ok": True}


@router.delete("/api/people/{person_id}")
def delete_person(person_id: str):
    core.db.delete_person(person_id)
    core.events.invalidate()
    return {"ok": True}


class OutlookSettings(outlook.Options):
    key: str


@router.put("/api/calendars/outlook")
def put_outlook(body: OutlookSettings):
    calendar = core.db.get_calendar(body.key)
    if not calendar or not outlook.supported(core.db, calendar):
        raise HTTPException(404, "Подписка Outlook не найдена")
    core.db.kv_set("settings:outlook:" + body.key, body.model_dump(exclude={"key"}))
    core.events.invalidate()
    _last_cache["at"] = 0.0
    return {"ok": True}


class CalendarPatch(BaseModel):
    people: list[str] | None = None
    person_id: str | None = None  # устаревшее: один владелец
    color: str | None = None
    hidden: bool | None = None
    private: bool | None = None


@router.patch("/api/calendars/{key:path}")
def patch_calendar(key: str, body: CalendarPatch):
    if not core.db.get_calendar(key):
        raise HTTPException(404, "Календарь не найден")
    core.db.update_calendar(key, body.model_dump(exclude_unset=True))
    core.events.invalidate()
    return {"ok": True}


class EscortIn(BaseModel):
    uid: str
    occurrence: str | None = None  # время начала вхождения; None — вся серия
    role: str                      # dropoff | pickup | mode
    person: str | None = None      # id взрослого, '-' — не нужно, None — снять назначение;
                                   # для role=mode: escort | together | home | None (автоматически)


@router.post("/api/escort")
def set_escort(body: EscortIn):
    if body.role not in ("dropoff", "pickup", "mode", "travel"):
        raise HTTPException(400, "role: dropoff, pickup, mode или travel")
    if body.role == "travel":
        if body.person is not None and not (body.person.isdigit() and int(body.person) <= 240):
            raise HTTPException(400, "travel: число минут от 0 до 240")
    elif body.role == "mode":
        if body.person not in (None, "escort", "together", "home"):
            raise HTTPException(400, "mode: escort, together или home")
    elif body.person not in (None, "-") and body.person not in {p["id"] for p in core.db.list_people()}:
        raise HTTPException(400, "Неизвестный человек")
    # Разовые замены важнее назначения на серию и при его смене сохраняются.
    core.db.set_escort(body.uid, body.occurrence or "*", body.role, body.person)
    core.events.invalidate()
    return {"ok": True}


class Place(BaseModel):
    words: str      # слова в названии или месте через запятую
    minutes: int    # сколько ехать


class EscortSettings(BaseModel):
    before_minutes: int = 30
    after_minutes: int = 30
    travel_buffer: int = 5     # запас к времени в пути
    places: list[Place] = []   # «секция, бассейн» → 25 минут
    home_words: str = "дома"   # через запятую; событие с таким словом — «дома»
    home_address: str = ""     # часть адреса: событие в этом месте — «дома»
    show_duties: bool = False  # показывать «Отвезти…/Забрать…» отдельными событиями у взрослых
    map_travel: bool = False   # считать время в дороге по карте (адреса уходят в OpenStreetMap)
    map_home: str = ""         # полный адрес дома для карты: «Екатеринбург, Малышева 1»


@router.put("/api/settings/escort")
def put_escort_settings(body: EscortSettings):
    if not (0 <= body.before_minutes <= 240 and 0 <= body.after_minutes <= 240
            and 0 <= body.travel_buffer <= 60 and all(0 <= p.minutes <= 240 for p in body.places)):
        raise HTTPException(400, "От 0 до 240 минут")
    core.db.kv_set("settings:escort", {**core.events.escort_settings(), **body.model_dump(exclude_unset=True)})
    core.events.invalidate()
    return {"ok": True}


@router.get("/api/free")
def get_free(people: str, start: str, end: str, day_from: str = "08:00", day_to: str = "22:00",
             min_minutes: int = 60, all_day: bool = False):
    ids = [p for p in people.split(",") if p]
    if not ids:
        raise HTTPException(400, "Выберите хотя бы одного человека")
    d0, d1 = date.fromisoformat(start[:10]), date.fromisoformat(end[:10])
    if d1 <= d0 or (d1 - d0).days > 62:
        raise HTTPException(400, "Период от 1 до 62 дней")
    s = datetime.combine(d0, time(0), core.tz)
    e = datetime.combine(d1, time(0), core.tz)
    return find_free(core.events.events(s, e), ids, d0, d1, core.tz,
                     time.fromisoformat(day_from), time.fromisoformat(day_to), max(15, min_minutes), all_day)


@router.get("/api/widget")
def get_widget(days: int = 2, people: str | None = None, date_from: date | None = None, week: bool = False,
               kindle: bool = False):
    """Готовые к показу события для виджета: сегодня (оставшиеся) и следующие дни."""
    days = 42 if kindle and week and days == 42 else max(1, min(days, 7))
    now = datetime.now(core.tz)
    if date_from is None and week:
        date_from = now.date() - timedelta(days=now.weekday())
    if date_from is not None and abs((date_from - now.date()).days) > 63:
        raise HTTPException(400, "Неделя вне доступного периода")
    start = datetime.combine(date_from or now.date(), time(0), core.tz)
    plist = {p["id"]: p for p in core.db.list_people() if not p["hidden"]}
    only = set(people.split(",")) if people else None
    evs = core.events.visible(core.events.events(start, start + timedelta(days=days)))
    today = datetime.combine(now.date(), time(0), core.tz)
    soon = bd.upcoming(core.db.birthdays(), core.events.events(today, today + timedelta(days=15)), today.date(), 14)[:2]
    from .. import countdown
    near = [c for c in countdown.upcoming(core.events, core.db, core.tz) if 0 <= c["days"] <= 90][:1]
    result = widget.build(evs, plist, core.tz, now, days, only, soon, near, start_date=date_from)
    if week:
        result["koreader_version"] = "0.5.2"
        result["calendars"] = [{"key": c["key"], "name": c["name"]} for c in core.db.list_calendars()
                               if not c["hidden"]]
    return result


# ---------- шаблоны поездок по дням недели ----------
class TemplateIn(BaseModel):
    id: int | None = None
    child_id: str
    weekday: int            # 0 — понедельник
    match: str = ""         # слова в названии; пусто — любое событие ребёнка в этот день
    dropoff: str = ""       # id взрослого, '-' — не нужно, '' — не задано
    pickup: str = ""


@router.get("/api/templates")
def list_templates():
    return core.db.templates()


@router.get("/api/templates/suggestions")
def template_suggestions():
    """Что похоже на правило: одного и того же водителя назначали вручную 3+ раза."""
    now = datetime.now(core.tz)
    start = datetime.combine(now.date(), time(0), core.tz) - timedelta(days=56)
    evs = core.events.events(start, start + timedelta(days=70))
    return escorts.suggest_templates(evs, core.db.templates())


@router.put("/api/templates")
def put_template(body: TemplateIn):
    ids = {p["id"] for p in core.db.list_people()}
    if body.child_id not in ids or not 0 <= body.weekday <= 6:
        raise HTTPException(400, "Некорректный ребёнок или день недели")
    for v in (body.dropoff, body.pickup):
        if v not in ("", "-") and v not in ids:
            raise HTTPException(400, "Неизвестный человек")
    tid = core.db.save_template(body.model_dump())
    core.events.invalidate()
    return {"ok": True, "id": tid}


@router.delete("/api/templates/{tid}")
def delete_template(tid: int):
    core.db.delete_template(tid)
    core.events.invalidate()
    return {"ok": True}


# ---------- дни рождения ----------
class BirthdayIn(BaseModel):
    id: int | None = None
    name: str
    month: int
    day: int
    year: int | None = None


@router.get("/api/birthdays")
def get_birthdays(days: int = 60, exclude_calendar: CalendarExclusions = None):
    start = core._today_start()
    evs = core.events.events(start, start + timedelta(days=min(max(days, 1), 120) + 1))
    if exclude_calendar:
        excluded = set(exclude_calendar)
        evs = [e for e in evs if visible_in_calendars(e, excluded)]
    return {"upcoming": bd.upcoming(core.db.birthdays(), evs, start.date(), min(max(days, 1), 120)),
            "all": core.db.birthdays()}


@router.put("/api/birthdays")
def put_birthday(body: BirthdayIn):
    try:
        date(body.year or 2000, body.month, body.day)
    except ValueError:
        raise HTTPException(400, "Некорректная дата")
    if not body.name.strip():
        raise HTTPException(400, "Укажите имя")
    return {"ok": True, "id": core.db.save_birthday(body.model_dump())}


@router.delete("/api/birthdays/{bid}")
def delete_birthday(bid: int):
    core.db.delete_birthday(bid)
    return {"ok": True}


# ---------- поиск ----------
_last_cache: dict = {"at": 0.0, "day": None, "svc": None, "events": []}


def _year_of_events() -> list[dict]:
    """События за год назад и полгода вперёд — для «последний раз». Сборка такого диапазона тяжёлая
    (шире окна ленты), поэтому храним 10 минут: правка свежего события станет видна с этой задержкой."""
    import time as _t
    today = core._today_start()
    if _last_cache["day"] != today or _last_cache["svc"] is not core.events or _t.time() - _last_cache["at"] > 600:
        _last_cache.update(events=core.events.events(today - timedelta(days=365), today + timedelta(days=183)),
                           at=_t.time(), day=today, svc=core.events)
    return _last_cache["events"]


@router.get("/api/search/last")
def search_last(q: str = "", people: str | None = None, exclude_calendar: CalendarExclusions = None):
    """«Когда последний раз?»: по названию/месту — последнее прошедшее и ближайшее будущее, по каждому человеку
    (до 4 человек; события без людей — общей строкой). Смотрит год назад и полгода вперёд."""
    q = " ".join(q.lower().split())
    if len(q) < 3:
        return {"items": []}
    who = {p for p in (people or "").split(",") if p}
    now = datetime.now(core.tz)
    today = core._today_start()
    by: dict[str, dict] = {}
    excluded = set(exclude_calendar or ())
    for e in _year_of_events():
        if excluded and not visible_in_calendars(e, excluded):
            continue
        if e.get("duty") or e.get("absent") or e.get("private"):
            continue
        if not (q in e["title"].lower() or q in (e.get("location") or "").lower()):
            continue
        ppl = [p for p in e["people"] if not p.startswith("_")] or [""]
        for pid in ppl:
            if who and pid not in who:
                continue
            slot = by.setdefault(pid, {"person": pid or None, "last": None, "next": None, "count": 0})
            s = core._parse_dt(e["start"]) if not e["all_day"] else datetime.combine(date.fromisoformat(e["start"][:10]), time(0), core.tz)
            brief = {"title": e["title"], "start": e["start"], "all_day": e["all_day"]}
            if s < now:
                slot["count"] += 1
                if not slot["last"] or e["start"] > slot["last"]["start"]:
                    slot["last"] = brief
            elif not slot["next"] or e["start"] < slot["next"]["start"]:
                slot["next"] = brief
    items = sorted(by.values(), key=lambda x: (x["last"] or {}).get("start", ""), reverse=True)[:4]
    return {"items": items}


@router.get("/api/search")
def search(q: str = "", people: str | None = None, calendar: str | None = None,
           start: str | None = None, end: str | None = None, exclude_calendar: CalendarExclusions = None):
    """Поиск по названию, месту и описанию; фильтры — люди (через запятую), календарь и период (даты).
    Без текста работает, если задан хотя бы один фильтр."""
    q = q.strip().lower()
    who = {p for p in (people or "").split(",") if p}
    if len(q) < 2 and not (who or calendar or start or end):
        return []
    today = core._today_start()
    try:
        a = datetime.combine(date.fromisoformat(start[:10]), time(0), core.tz) if start else today - timedelta(days=60)
        z = datetime.combine(date.fromisoformat(end[:10]), time(0), core.tz) + timedelta(days=1) if end else today + timedelta(days=330)
    except ValueError:
        raise HTTPException(400, "Даты вида ГГГГ-ММ-ДД")
    if z <= a or (z - a) > timedelta(days=800):
        raise HTTPException(400, "Некорректный период")
    found = []
    excluded = set(exclude_calendar or ())
    for e in core.events.events(a, z):
        if e.get("duty") or (excluded and not visible_in_calendars(e, excluded)):
            continue
        if len(q) >= 2 and not (q in e["title"].lower() or q in (e.get("location") or "").lower()
                                or q in (e.get("description") or "").lower()):
            continue
        if who and not (who & set(e["people"])):
            continue
        if calendar and calendar not in (e.get("calendars") or []):
            continue
        found.append(e)
    found.sort(key=lambda e: e["start"])
    return found[:300]


@router.get("/api/unusual")
def get_unusual(start: str | None = None, exclude_calendar: CalendarExclusions = None):
    """«Необычная неделя»: чем неделя (с понедельника даты start, по умолчанию текущая) отличается от обычной (unusual.py)."""
    try:
        d = date.fromisoformat(start[:10]) if start else datetime.now(core.tz).date()
    except ValueError as e:
        raise HTTPException(400, "Дата в формате ГГГГ-ММ-ДД") from e
    monday = d - timedelta(days=d.weekday())
    people = [p for p in core.db.list_people() if not p["hidden"]]
    return {"week": monday.isoformat(), "items": unusual.week(core.events, monday, core.tz, people, excluded=set(exclude_calendar or ()))}
