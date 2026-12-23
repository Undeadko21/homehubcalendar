"""Предварительная занятость в опубликованных календарях Outlook, не ответ участника."""
from typing import Literal

from pydantic import BaseModel, ValidationError

from .db import Database


class Options(BaseModel):
    mode: Literal["highlight", "all", "hide"] = "highlight"
    busy: bool = True
    remind: bool = True


def options(db: Database, key: str) -> dict:
    value, _ = db.kv_get("settings:outlook:" + key)
    try:
        return Options.model_validate(value or {}, strict=True).model_dump()
    except ValidationError:
        # Старый или повреждённый файл переноса не должен ломать ленту.
        return Options().model_dump()


def supported(db: Database, calendar: dict) -> bool:
    # Не передаём клиенту адрес подписки. Маркер есть даже у обычных встреч.
    return calendar["remote_id"] == "feed" and bool(db.query(
        "SELECT 1 FROM objects WHERE calendar_key=? AND ics LIKE ? LIMIT 1",
        (calendar["key"], "%\nX-MICROSOFT-CDO-BUSYSTATUS:%")))


def combine(event: dict, copies: list[tuple]) -> None:
    """У общей встречи учитываем настройки владельцев исходных календарей отдельно."""
    if not any(pref for _, pref, _ in copies):
        return
    event["tentative"] = all(highlight for _, _, highlight in copies)
    for option, field in (("busy", "tentative_free_people"), ("remind", "tentative_muted_people")):
        excluded = []
        for pid in event["people"]:
            # Участники, назначенные вручную, могут не иметь собственного календаря.
            own = [copy for copy in copies if pid in copy[0]] or copies
            if all(pref and not pref[option] for _, pref, _ in own):
                excluded.append(pid)
        if excluded and len(excluded) == len(event["people"]):
            event["tentative_" + option] = False
            if option == "busy":
                event["busy"] = False
        elif excluded:
            event[field] = excluded
