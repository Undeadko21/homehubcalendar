"""KOReader — отдельное отзывное разрешение только на чтение списков, добавление и отметки."""
import hashlib
import hmac
import secrets

from fastapi import APIRouter, HTTPException, Request, Response
from pydantic import BaseModel, ConfigDict, Field

from .. import core

router = APIRouter()
PATH = "/api/kindle/lists"
KEY = "auth:kindle-lists"
REQUESTS = "kindle:requests"


class Grant(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")
    enabled: bool


class Command(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid", str_strip_whitespace=True)
    request_id: str = Field(pattern=r"^[a-zA-Z0-9_:-]{8,80}$")


class Add(Command):
    list_id: int = Field(gt=0, le=2**63 - 1)
    text: str = Field(min_length=1, max_length=500)


class Mark(Command):
    item_id: int = Field(gt=0, le=2**63 - 1)
    done: bool


def _digest(text: str) -> str:
    return hashlib.sha256(text.encode()).hexdigest()


@router.put("/api/access/kindle")
def grant(body: Grant, response: Response):
    code = "kl1." + secrets.token_urlsafe(24) if body.enabled else ""
    core.db.kv_set(KEY, _digest(code) if code else None)
    response.headers["Cache-Control"] = "no-store"
    return {"token": code}


def allowed(request: Request) -> bool:
    token = request.headers.get("x-kindle-token", "")
    return len(token) == 36 and hmac.compare_digest(core.db.kv_get(KEY)[0] or "", _digest(token))


def _snapshot(request: Request, response: Response) -> dict:
    if not allowed(request):
        raise HTTPException(401, "Нужен код для списков")
    response.headers["Cache-Control"] = "no-store"
    return {"lists": [{"id": group["id"], "name": group["name"],
                       "items": [{k: item[k] for k in ("id", "text", "done")} for item in group["items"]]}
                      for group in core.db.lists()]}


@router.get(PATH)
def lists(request: Request, response: Response):
    return _snapshot(request, response)


@router.post(PATH)
def apply(body: Add | Mark, request: Request, response: Response):
    db = core.db
    # Проверяем разрешение ещё раз под блокировкой, чтобы исключить гонку с отзывом.
    with db.tx():
        if not allowed(request):
            raise HTTPException(401, "Нужен код для списков")
        requests = db.kv_get(REQUESTS)[0] or {}
        signature = _digest(body.model_dump_json())
        previous = requests.get(body.request_id)
        if previous is not None:
            if signature != previous:
                raise HTTPException(409, "Номер команды уже использован")
        else:
            if isinstance(body, Add):
                if not db.query("SELECT 1 FROM lists WHERE id=?", (body.list_id,)):
                    raise HTTPException(404, "Список удалён")
                db.add_item(body.list_id, body.text)
            else:
                if not db.query("SELECT 1 FROM list_items WHERE id=?", (body.item_id,)):
                    raise HTTPException(404, "Запись удалена")
                db.update_item(body.item_id, {"done": body.done})
            requests[body.request_id] = signature
            db.kv_set(REQUESTS, dict(list(requests.items())[-2048:]))
        return _snapshot(request, response)
