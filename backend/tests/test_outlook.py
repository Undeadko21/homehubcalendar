from datetime import datetime, timedelta

from app import freetime, reminders, snapshot, widget

KEY = "ics1/feed"
URL = "/api/calendars/outlook"


def add(api, key=KEY, owner="anna", status="TENTATIVE", extra="", uid="demo"):
    db = api.core.db
    db.touch_calendar(key, key.split("/")[0], "feed", "Demo", {"people": [owner]})
    db.put_object(key, uid, f"""BEGIN:VCALENDAR
VERSION:2.0
BEGIN:VEVENT
UID:{uid}
DTSTART:20261223T130000
DTEND:20261223T140000
SUMMARY:Demo
STATUS:CONFIRMED
X-MICROSOFT-CDO-BUSYSTATUS:{status}
{extra}END:VEVENT
END:VCALENDAR""")
    api.core.events.invalidate()


def settings(api, mode, busy=True, remind=True):
    assert api.put(URL, json=dict(key=KEY, mode=mode, busy=busy, remind=remind)).status_code == 200


def items(api):
    return api.get("/api/events?start=2026-12-23&end=2026-12-26").json()


def config(api):
    return {c["key"]: c.get("outlook") for c in api.get("/api/config").json()["calendars"]}


def test_modes_and_recurrence(api):
    add(api, extra="""RRULE:FREQ=DAILY;COUNT=3
END:VEVENT
BEGIN:VEVENT
UID:demo
SUMMARY:Demo
RECURRENCE-ID:20261224T130000
DTSTART:20261224T130000
DTEND:20261224T140000
X-MICROSOFT-CDO-BUSYSTATUS:BUSY
""")
    assert config(api)[KEY] == dict(mode="highlight", busy=True, remind=True)
    assert [e["tentative"] for e in items(api)] == [True, False, True]
    settings(api, "all")
    assert [e["tentative"] for e in items(api)] == [False] * 3
    settings(api, "hide")
    assert [e["start"][:10] for e in items(api)] == ["2026-12-24"]
    settings(api, "highlight")
    assert len(items(api)) == 3
    assert config(api)["ya/home"] is None
    assert api.put(URL, json=dict(key="ya/home", mode="hide")).status_code == 404
    assert api.put(URL, json=dict(key=KEY, mode="unknown")).status_code == 422
    settings(api, "hide")
    api.core.db.remove_source("ics1")
    add(api)
    assert config(api)[KEY]["mode"] == "highlight"


def test_independent_switches_and_compact_views(api):
    add(api)
    tz = api.core.tz
    now = datetime(2026, 12, 23, 10, tzinfo=tz)
    def busy(events):
        return freetime.find_free(events, ["anna"], now.date(), now.date()+timedelta(days=1), tz)[0]["busy"]
    def alerts(events):
        return [r for r in reminders.build(events, [], now, tz, None, event_rules={"anna": [15]}) if r["kind"] == "event"]
    assert busy(items(api)) and alerts(items(api))
    settings(api, "highlight", False, False)
    events = items(api)
    assert not busy(events) and not alerts(events)
    for result in (snapshot._compact(events[0], set()), widget.build(events, {}, tz, now)["days"][0]["events"][0]):
        assert result["tentative"] and not result["tentative_busy"] and not result["tentative_remind"]
        assert "_copies" not in result
    settings(api, "all", True, False)
    assert busy(items(api)) and not alerts(items(api))
    settings(api, "all", False, True)
    assert not busy(items(api)) and alerts(items(api))


def test_merged_meeting_preserves_other_owner(api):
    add(api)
    api.core.db.upsert_person({"id": "p", "name": "П"})
    add(api, "ics2/feed", "p", "BUSY")
    settings(api, "highlight", False, False)
    e, = items(api)
    assert e["tentative"] is False
    assert e["tentative_free_people"] == e["tentative_muted_people"] == ["anna"]
    assert e["busy"]
    settings(api, "hide")
    e, = items(api)
    assert e["people"] == ["p"] and e["calendars"] == ["ics2/feed"]


def test_visible_copy_still_records_changes(api, monkeypatch):
    from app import changes
    add(api)
    svc = api.core.events
    tomorrow = datetime.now(api.core.tz) + timedelta(days=1)
    event = dict(items(api)[0], start=tomorrow.isoformat(), end=(tomorrow + timedelta(hours=1)).isoformat())
    hidden = {(event["uid"], event["start"])}
    recorded = []
    monkeypatch.setattr(changes, "record", lambda db, found, *args: recorded.extend(found))
    svc._track_changes([event], hidden)
    svc._track_changes([{**event, "title": "Изменение"}], hidden)
    assert len(recorded) == 1
    svc._track_changes([], hidden)
    svc._track_changes([event])
    assert len(recorded) == 1


def test_portable_preferences(api):
    from app import portable
    add(api)
    settings(api, "hide")
    data = portable.export(api.core.db, "test")
    key = "settings:outlook:" + KEY
    assert data["kv"][key]["mode"] == "hide"
    data["kv"][key] = {"mode": "bad"}
    portable.import_(api.core.db, data)
    assert config(api)[KEY]["mode"] == "highlight"


def test_tentative_sources_in_snapshot_even_without_highlight(api):
    add(api)
    settings(api, "all")
    add(api, key="ics2/feed", status="BUSY")
    row, = items(api)
    assert not row["tentative"]
    assert snapshot._compact(row, set())["tentative_calendars"] == [KEY]
