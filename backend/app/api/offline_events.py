"""Запись из очереди приложения через обычную сессию. Токен виджета остаётся только для чтения."""
from __future__ import annotations

import hashlib
from datetime import date, datetime, time
from typing import Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException
from pydantic import BaseModel, ConfigDict, Field

from .. import core, offline, writer

router = APIRouter()


class Command(BaseModel):
    model_config = ConfigDict(extra="forbid")
    id: UUID
    offline_scope: str = Field(min_length=1, max_length=128)
    action: Literal["create", "update", "delete"]
    calendar: str = Field(min_length=1, max_length=1024)
    uid: str | None = Field(None, max_length=1024)
    revision: str | None = Field(None, max_length=128)
    title: str | None = Field(None, max_length=1000)
    start: str | None = Field(None, max_length=64)
    end: str | None = Field(None, max_length=64)
    all_day: bool = False
    location: str | None = Field(None, max_length=2000)
    people: list[str] | None = Field(None, max_length=100)


def conflict(code: str, message: str):
    raise HTTPException(409, {"code": code, "message": message})


def _fields(cmd: Command) -> dict:
    if not cmd.title or not cmd.title.strip() or not cmd.start or not cmd.end:
        raise HTTPException(400, "Нужны название, начало и конец события")
    try:
        if cmd.all_day:
            start, end = (datetime.combine(date.fromisoformat(x), time.min, core.tz) for x in (cmd.start, cmd.end))
        else:
            start, end = (datetime.fromisoformat(x) for x in (cmd.start, cmd.end))
            if not start.tzinfo or not end.tzinfo:
                raise ValueError
        if end <= start:
            raise ValueError
    except (ValueError, OverflowError):
        raise HTTPException(400, "Проверьте даты, время и часовой пояс") from None
    return dict(title=cmd.title.strip(), start=start, end=end, all_day=cmd.all_day)


def _write(cmd: Command) -> str:
    cal = core.db.get_calendar(cmd.calendar)
    if not cal or cal["hidden"] or cal["private"] or not core._writable(cmd.calendar):
        conflict("gone", "Календарь недоступен для записи")
    if cmd.action == "create":
        if cmd.uid or cmd.revision:
            raise HTTPException(400, "Для нового события не нужна предыдущая версия")
        uid, _ = core._create_event(calendar=cmd.calendar, **_fields(cmd), location=cmd.location or "",
                                    description="", repeat=None, people=cmd.people)
        return uid
    if not cmd.uid or not cmd.revision:
        conflict("conflict", "Обновите расписание перед изменением")
    found = core.db.find_object(cmd.uid, cmd.calendar)
    if not found:
        conflict("gone", "Событие больше не найдено")
    calendar, href, ics = found
    if (not offline.single(ics) or writer.uid_of(ics) != cmd.uid or
            cmd.revision != offline.version(calendar, ics, core.db.event_people().get(cmd.uid))):
        conflict("conflict", "Событие изменилось на сервере. Сверьте его с вашей правкой.")
    core.make_target(calendar)
    if cmd.action == "delete":
        # До подтверждения CalDAV сохраняем участников на случай отката удаления.
        core.ws.delete(calendar, href, ics)
    else:
        fields = _fields(cmd)
        if cmd.location is not None:
            fields["location"] = cmd.location
        if cmd.people is not None:
            raise HTTPException(400, "Менять участников существующего события можно только онлайн")
        core.ws.update(calendar, href, ics, writer.apply_edit(ics, fields, core.tz))
    return cmd.uid


@router.post("/api/offline/event")
def accept(cmd: Command):
    key = str(cmd.id)
    fingerprint = hashlib.sha256(cmd.model_dump_json().encode()).hexdigest()
    # Нельзя потерять квитанцию при обрыве ответа или начать сетевую запись до commit.
    with core.ws.defer(), core.db.tx() as conn:
        if cmd.offline_scope != offline.scope(core.db):
            conflict("scope", "Подключён другой календарь")
        receipt = conn.execute("SELECT * FROM offline_receipts WHERE id=?", (key,)).fetchone()
        if receipt:
            if receipt["fingerprint"] != fingerprint:
                conflict("conflict", "Этот номер команды уже использован для другой правки")
            if receipt["status"] == "pending" and not any(
                op["id"] == receipt["queue_id"] for op in core.ws.queue()
            ):
                # Старый образ мог завершить операцию при откате, не обновив квитанцию.
                conflict("conflict", "Нет подтверждения записи. Проверьте календарь и журнал изменений.")
            if receipt["status"] not in ("sent", "pending"):
                conflict("conflict", "Правка не отправлена. Проверьте журнал изменений и обновите расписание.")
            return {"ok": True, "uid": receipt["uid"], "pending": receipt["status"] == "pending"}
        try:
            uid = _write(cmd)
        except writer.WriteError as exc:
            raise HTTPException(400, str(exc)) from exc
        # Удаление ещё не отправленного создания может просто убрать команду из очереди.
        queue_id = core.ws.journal()[-1].get("queue_id")
        if cmd.action == "delete" and not queue_id and not core.db.find_object(uid):
            core.db.set_event_people(uid, None)
        conn.execute("INSERT INTO offline_receipts(id, fingerprint, uid, queue_id, status) VALUES (?,?,?,?,?)",
                     (key, fingerprint, uid, queue_id, "pending" if queue_id else "sent"))
        result = {"ok": True, "uid": uid, "pending": bool(queue_id)}
    core.events.invalidate()
    core.wake_write_queue()
    return result
