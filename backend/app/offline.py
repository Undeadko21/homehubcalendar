"""Версия локального события фиксируется при разборе объекта, до кэширования ленты."""
from __future__ import annotations

import hashlib
import json
import re
from uuid import uuid4

from .db import Database


def scope(db: Database) -> str:
    """Идентификатор набора данных, не даёт прав на чтение или запись."""
    key = "offline:scope"
    value, _ = db.kv_get(key)
    if value:
        return value
    with db.tx():
        value, _ = db.kv_get(key)
        if not value:
            value = str(uuid4())
            db.kv_set(key, value)
        return value


def single(ics: str) -> bool:
    # Не менять весь объект, если вместе с ним уйдут другие вхождения.
    # Летнее время в VTIMEZONE тоже может содержать RRULE.
    events = re.findall(r"^BEGIN:VEVENT\r?$(.*?)^END:VEVENT\r?$", ics, re.I | re.M | re.S)
    return len(events) == 1 and not re.search(
        r"^(?:RRULE|RDATE|EXRULE|EXDATE|RECURRENCE-ID)[:;]", events[0], re.I | re.M)


def version(calendar: str, ics: str, people: list[str] | None) -> str:
    data = json.dumps([calendar, ics, people], ensure_ascii=False, separators=(",", ":"))
    return hashlib.sha256(data.encode()).hexdigest()
