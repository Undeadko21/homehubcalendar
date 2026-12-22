import sqlite3
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta
from uuid import uuid4

import pytest

PATH = "/api/offline/event"


def snapshot(api):
    return api.get("/api/snapshot").json()


@pytest.fixture
def create(api):
    snap = snapshot(api)
    assert snap["calendars"][0]["writable"]
    start = datetime.now(api.core.tz).replace(hour=10, minute=0, second=0, microsecond=0) + timedelta(days=1)
    return dict(id=str(uuid4()), offline_scope=snap["offline_scope"], calendar="ya/home", action="create",
                title="Школа", start=start.isoformat(), end=(start + timedelta(hours=1)).isoformat(), people=["anna"])


def test_lost_reply_edit_and_delete(api, create):
    with ThreadPoolExecutor(max_workers=2) as pool:
        a, b = list(pool.map(lambda _: api.post(PATH, json=create).json(), range(2)))
    assert a == b and a["pending"] and a["ok"]
    assert len(api.core.ws.queue()) == 1
    assert api.core.ws.flush()["done"] == 1
    assert api.post(PATH, json=create).json() == dict(a, pending=False)
    assert api.fake.n == 1
    event = snapshot(api)["events"][0]
    assert event["calendar"] == "ya/home"
    edit = dict(create, id=str(uuid4()), uid=a["uid"], revision=event["revision"], title="Урок", action="update")
    edit.pop("people")
    assert api.post(PATH, json=edit).json()["pending"]
    modified = snapshot(api)["events"][0]
    assert modified["title"] == "Урок" and modified["revision"] != event["revision"]
    assert api.core.db.event_people()[a["uid"]] == ["anna"]
    assert api.post(PATH, json=dict(edit, id=str(uuid4()), action="delete")).status_code == 409
    assert api.core.ws.flush()["done"] == 1
    delete = dict(edit, id=str(uuid4()), action="delete", revision=modified["revision"])
    assert api.post(PATH, json=delete).json()["pending"]
    assert api.core.ws.flush()["done"] == 1 and not api.fake.store
    assert not api.post(PATH, json=delete).json()["pending"]
    assert api.post(PATH, json=dict(delete, id=str(uuid4()))).json()["detail"]["code"] == "gone"
    assert not api.post(PATH, json=create).json()["pending"]
    assert not snapshot(api)["events"]


def test_rejection_and_wrong_scope(api, create):
    assert api.post(PATH, json=dict(create, offline_scope="somewhere")).json()["detail"]["code"] == "scope"
    assert api.post(PATH, json=dict(create, calendar="ya/unknown")).status_code == 409
    assert api.post(PATH, json=dict(create, start=create["end"])).status_code == 400
    assert api.post(PATH, json=dict(create, title=" ")).status_code == 400
    assert api.post(PATH, json=dict(create, start="2026-01-01T10:00:00")).status_code == 400
    assert not api.core.ws.queue()
    assert api.post(PATH, json=create).status_code == 200
    assert api.post(PATH, json=dict(create, title="Другое")).status_code == 409


def test_rollback(api, create, monkeypatch):
    def fail(*args):
        raise sqlite3.OperationalError("storage")
    with monkeypatch.context() as m:
        m.setattr(api.core.db, "set_event_people", fail)
        with pytest.raises(sqlite3.OperationalError):
            api.post(PATH, json=create)
    assert not api.core.ws.queue() and not api.core.db.query("SELECT * FROM offline_receipts")
    assert not api.core.db.objects_for("ya/home")
    assert api.post(PATH, json=create).status_code == 200


def test_remote_conflict(api, create, monkeypatch):
    from app.writer import WriteConflict
    def conflict(*args):
        raise WriteConflict("Изменено", None)
    monkeypatch.setattr(api.fake, "create", conflict)
    assert api.post(PATH, json=create).json()["pending"]
    api.core.ws.flush()
    assert api.post(PATH, json=create).json()["detail"]["code"] == "conflict"
    assert not api.core.ws.queue()


def test_widget_cannot_write(api, create, monkeypatch):
    from app import access
    monkeypatch.setattr(api.core.settings, "pin", "test-only")
    api.cookies.clear()
    headers = {"X-Widget-Token": access.token(api.core.db, "widget") or "invalid"}
    assert api.post(PATH, json=create, headers=headers).status_code == 401
    assert not api.core.ws.queue()


def test_all_day_and_new_people_revision(api, create):
    tomorrow = datetime.fromisoformat(create["start"]).date()
    body = dict(create, start=tomorrow.isoformat(), end=(tomorrow + timedelta(days=1)).isoformat(), all_day=True)
    uid = api.post(PATH, json=body).json()["uid"]
    event = snapshot(api)["events"][0]
    assert event["all_day"] and event["end"] == body["end"]
    api.core.db.set_event_people(uid, [])
    delete = dict(body, id=str(uuid4()), uid=uid, action="delete", revision=event["revision"])
    assert api.post(PATH, json=delete).status_code == 409


@pytest.mark.parametrize("kind", ["update", "delete"])
@pytest.mark.parametrize("external_change", [False, True])
def test_failure_restores_event_and_people(api, create, monkeypatch, kind, external_change):
    from app.writer import WriteConflict, WriteError
    uid = api.post(PATH, json=dict(create, people=[])).json()["uid"]
    assert api.core.ws.flush()["done"] == 1
    old = snapshot(api)["events"][0]
    edit = dict(create, id=str(uuid4()), uid=uid, revision=old["revision"], title="Другое", action=kind)
    edit.pop("people")
    assert api.post(PATH, json=edit).json()["pending"]

    def fail(*args):
        if external_change:
            raise WriteConflict("Изменено", next(iter(api.fake.store.values())))
        raise WriteError("Отказ")

    monkeypatch.setattr(api.fake, kind, fail)
    assert api.core.ws.flush()["failed"] == 1
    assert api.post(PATH, json=edit).status_code == 409
    current = snapshot(api)["events"][0]
    assert current["title"] == old["title"] and current["people"] == old["people"] == ["_unassigned"]


def test_recurrences_and_private_details_are_not_editable(api, create):
    from app import offline, snapshot as snap
    assert not offline.single("BEGIN:VEVENT\r\nRRULE:FREQ=DAILY\r\nEND:VEVENT\r\n")
    item = dict(uid="single", revision="123", calendars=["ya/home"])
    for extra in [dict(recurring=True), dict(private=True), dict(calendars=["ya/home", "ya/work"])]:
        assert "revision" not in snap._compact(item | extra, {"ya/home"})


def test_unknown_receipt_after_old_image_flush(api, create):
    assert api.post(PATH, json=create).json()["pending"]
    api.core.ws._save_queue([])  # образ, не умеющий обновить квитанцию
    retry = api.post(PATH, json=create)
    assert retry.status_code == 409 and retry.json()["detail"]["code"] == "conflict"
    assert not api.core.ws.queue() and len(api.core.db.objects_for("ya/home")) == 1
