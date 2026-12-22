from datetime import datetime

import pytest

URL = "/api/devices/sync"
REPORT = {"pending": 2, "conflicts": 1, "synced_at": "2026-12-29T13:00:15+05:00"}


def test_sync_session_only(api, monkeypatch):
    assert api.post(URL, json=REPORT).json() == {"ok": False}
    monkeypatch.setattr(api.core.settings, "pin", "1234", raising=False)
    assert api.post(URL, json=REPORT).status_code == 401
    assert api.post("/api/login", json={"pin": "1234"}).status_code == 200
    first = api.get("/api/devices").json()["devices"][0]
    assert "sync" not in first
    api.cookies.clear()
    assert api.post("/api/login", json={"pin": "1234"}).status_code == 200
    r = api.post(URL, json={**REPORT, "id": first["id"], "title": "Скрыто"},
                 headers={"User-Agent": "HomeHubApp/1.9.0 (Mac)"})
    assert r.json() == {"ok": True}
    devices = api.get("/api/devices").json()
    current = next(d for d in devices["devices"] if d["current"])
    assert current["os"] == "mac" and current["app"] == "1.9.0"
    assert any("конфликт" in n["text"] for n in current["notes"])
    assert datetime.fromisoformat(current["sync"]["reported_at"]).tzinfo
    assert current["sync"] == {**REPORT, "reported_at": current["sync"]["reported_at"]}
    assert "sync" not in next(d for d in devices["devices"] if not d["current"])
    assert api.post(URL, json={"conflicts": 0, "pending": 0}).json()["ok"]
    row = next(d for d in api.get("/api/devices").json()["devices"] if d["current"])
    assert row["sync"]["pending"] == row["sync"]["conflicts"] == 0
    assert row["sync"]["synced_at"] == REPORT["synced_at"]
    assert api.delete("/api/sessions/" + current["id"]).status_code == 200
    assert api.post(URL, json=REPORT).status_code == 401


@pytest.mark.parametrize("bad", [{"conflicts": -1}, {"pending": True}, {"pending": 10**8},
                                 {"synced_at": "not-a-date"}, {"synced_at": "2026-12-29T13:00:00"}])
def test_bad_sync_report(api, bad):
    assert api.post(URL, json={**REPORT, **bad}).status_code == 422
