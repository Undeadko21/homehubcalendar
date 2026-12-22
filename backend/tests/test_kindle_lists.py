from app import access


def grant(api, enabled=True):
    r = api.put("/api/access/kindle", json={"enabled": enabled})
    assert r.headers["cache-control"] == "no-store"
    return {"X-Kindle-Token": r.json()["token"]}


PATH = "/api/kindle/lists"


def test_access_is_scoped(api, monkeypatch):
    assert api.get(PATH).status_code == 401
    monkeypatch.setattr(api.core.settings, "pin", "1234", raising=False)
    assert api.put("/api/access/kindle", json={"enabled": True}).status_code == 401
    assert api.post("/api/login", json={"pin": "1234"}).status_code == 200
    token = grant(api)
    assert api.get("/api/access").json()["kindle_lists"]
    assert api.get(PATH).status_code == 401
    new = grant(api)
    assert api.get(PATH, headers=token).status_code == 401
    assert api.get(PATH, headers=new).status_code == 200
    api.cookies.clear()
    assert api.get("/api/lists", headers=new).status_code == 401
    assert api.get("/api/snapshot", headers=new).status_code == 401
    assert api.put("/api/access/kindle", headers=new, json={"enabled": True}).status_code == 401
    widget = {"X-Widget-Token": access.token(api.core.db, "widget")}
    assert api.get(PATH, headers=widget).status_code == 401
    assert api.post(PATH, headers=widget, json={}).status_code == 401


def test_retries_and_revocation(api):
    lid = api.core.db.add_list("Магазин")
    h = grant(api)
    add = {"request_id": "request-1", "list_id": lid, "text": "Яблоки"}

    def send(data):
        return api.post(PATH, headers=h, json=data)

    def items():
        return next(g for g in api.get(PATH, headers=h).json()["lists"] if g["id"] == lid)["items"]

    assert send(add).status_code == send(add).status_code == 200
    assert len(items()) == 1
    iid = items()[0]["id"]
    assert items() == [{"id": iid, "text": "Яблоки", "done": False}]
    assert send({**add, "text": "Другой текст"}).status_code == 409
    assert send({**add, "list_id": 0}).status_code == 422
    assert send({**add, "text": "   "}).status_code == 422
    assert send({**add, "item_id": iid, "done": True}).status_code == 422
    mark = {"request_id": "request-2", "item_id": iid, "done": True}
    assert send(mark).status_code == 200
    assert items()[0]["done"]
    assert send({**mark, "request_id": "request-3", "done": False}).status_code == 200
    assert send(mark).status_code == 200
    assert not items()[0]["done"]
    grant(api, False)
    assert send(add).status_code == 401
    assert api.get(PATH, headers=h).status_code == 401
