"""Устройства, вошедшие в календарь: у каждого свой секрет в cookie `homecal_auth` (`s.<секрет>`), в базе хранится только его хэш.

Список можно просматривать и отключать устройства по одному. Старые cookie (общий HMAC пароля) принимаются, пока их не отключат
кнопкой «Отключить все», и при первом же запросе заменяются личной сессией. Смена пароля (PIN) отключает всех."""
from __future__ import annotations

import hashlib
import hmac
import re
import secrets
import threading
from datetime import datetime, timedelta, timezone

from .db import Database

KEY = "auth:sessions"      # префикс auth: — хранится зашифрованным
LEGACY_KEY = "auth:legacy_off"
MAX = 100
TOUCH = timedelta(minutes=10)    # как часто обновлять «последний визит» (чтобы не писать в базу на каждый запрос)


def pin_fingerprint(pin: str) -> str:
    return hmac.new(pin.encode(), b"session-v1", hashlib.sha256).hexdigest()[:16]


def _key(secret: str) -> str:
    return hashlib.sha256(secret.encode()).hexdigest()[:32]


def device_label(ua: str) -> str:
    """«iPhone · Safari», «Android · приложение», «Mac · Chrome» — по User-Agent, чтобы человек узнал своё устройство."""
    ua = ua or ""
    low = ua.lower()
    if "iphone" in low:
        os_ = "iPhone"
    elif "ipad" in low:
        os_ = "iPad"
    elif "android" in low:
        os_ = "Android"
    elif "macintosh" in low or "mac os" in low or "darwin" in low or "(mac)" in low:
        os_ = "Mac"
    elif "windows" in low:
        os_ = "Windows"
    elif "linux" in low:
        os_ = "Linux"
    else:
        os_ = "Устройство"
    if "homehubapp" in low:
        app = "приложение"
    elif "edg/" in low:
        app = "Edge"
    elif "firefox" in low:
        app = "Firefox"
    elif "chrome" in low or "crios" in low:
        app = "Chrome"
    elif "safari" in low:
        app = "Safari"
    else:
        app = "браузер"
    return f"{os_} · {app}"


def app_version(ua: str) -> str | None:
    """Версия нашего приложения из User-Agent (`HomeHubApp/2.11.0`); None — обычный браузер."""
    m = re.search(r"HomeHubApp/([0-9][\w.]{0,15})", ua or "")
    return m.group(1) if m else None


def platform(ua: str) -> str:
    low = (ua or "").lower()
    if "iphone" in low or "ipad" in low:
        return "ios"
    if "android" in low:
        return "android"
    if "macintosh" in low or "mac os" in low or "(mac)" in low:
        return "mac"
    return "other"


class Sessions:
    def __init__(self, db: Database):
        self.db = db
        self._lock = threading.Lock()
        self._d: dict | None = None

    def _data(self) -> dict:
        if self._d is None:
            value, _ = self.db.kv_get(KEY)
            self._d = dict(value or {})
        return self._d

    def _save(self) -> None:
        self.db.kv_set(KEY, self._d or {})

    # --- старые cookie ---
    def legacy_ok(self) -> bool:
        value, _ = self.db.kv_get(LEGACY_KEY)
        return not value

    def create(self, pinfp: str, label: str, ip: str, via: str, now: datetime | None = None, ua: str = "") -> str:
        now = now or datetime.now()
        secret = secrets.token_urlsafe(32)
        with self._lock:
            d = self._data()
            d[_key(secret)] = {"label": label[:60], "ip": ip[:64], "via": via, "pin": pinfp,
                               "created": now.isoformat(timespec="seconds"), "last": now.isoformat(timespec="seconds"),
                               "app": app_version(ua), "os": platform(ua)}
            if len(d) > MAX:
                for k in sorted(d, key=lambda k: d[k]["last"])[: len(d) - MAX]:
                    d.pop(k, None)
            self._save()
        return secret

    def check(self, secret: str, pinfp: str, ip: str = "", now: datetime | None = None, ua: str = "") -> str | None:
        """Ключ сессии, если секрет действителен для текущего пароля; иначе None."""
        k = _key(secret)
        rec = self._data().get(k)
        if not rec or not hmac.compare_digest(rec.get("pin", ""), pinfp):
            return None
        now = now or datetime.now()
        try:
            stale = now - datetime.fromisoformat(rec["last"]) > TOUCH
        except ValueError:
            stale = True
        if stale:
            with self._lock:
                rec["last"] = now.isoformat(timespec="seconds")
                if ip:
                    rec["ip"] = ip[:64]
                if ua and (app_version(ua) or not rec.get("app")):   # фоновая синхронизация может не передать версию
                    rec["app"], rec["os"], rec["label"] = app_version(ua), platform(ua), device_label(ua)[:60]
                self._save()
        return k

    def hello(self, key: str, code: str, model: str) -> bool:
        """Приложение сообщает свой код в облаке и модель: так вход и файл команд сходятся в одну строку «Устройств»."""
        with self._lock:
            rec = self._data().get(key)
            if not rec:
                return False
            new = {"code": code[:40], "model": model[:40]}
            if rec.get("dev") != new:
                rec["dev"] = new
                self._save()
            return True

    def report_sync(self, key: str, pending: int, conflicts: int, synced_at: str | None, ua: str) -> bool:
        with self._lock:
            rec = self._data().get(key)
            if not rec:
                return False
            now = datetime.now(timezone.utc)
            previous = rec.get("sync") or {}
            # Время отчёта ставит сервер. Клиент может сообщить об очереди без нового снимка.
            report = {"pending": pending, "conflicts": conflicts,
                      "synced_at": synced_at or previous.get("synced_at"),
                      "reported_at": now.isoformat(timespec="seconds")}
            version = app_version(ua)
            identity = {}
            if version and platform(ua) != "other":
                identity = {"app": version, "os": platform(ua), "label": device_label(ua)}
            # Не перезаписываем все сессии из-за одинаковых отчётов в фоне.
            if (previous and previous.get("pending") == pending and previous.get("conflicts") == conflicts
                    and previous.get("synced_at") == report["synced_at"]
                    and all(rec.get(k) == v for k, v in identity.items())
                    and now - datetime.fromisoformat(previous["reported_at"]) < TOUCH):
                return True
            rec.update(sync=report, **identity)
            self._save()
            return True

    def listing(self, current: str | None) -> list[dict]:
        d = self._data()
        out = [{"id": k[:12], "label": v.get("label", ""), "ip": v.get("ip", ""), "via": v.get("via", ""),
                "created": v.get("created"), "last": v.get("last"), "current": k == current,
                "app": v.get("app"), "os": v.get("os"), "dev": v.get("dev"),
                "sync": v.get("sync")} for k, v in d.items()]
        return sorted(out, key=lambda r: r["last"] or "", reverse=True)

    def revoke(self, pub_id: str) -> bool:
        with self._lock:
            d = self._data()
            hit = [k for k in d if k[:12] == pub_id]
            for k in hit:
                d.pop(k, None)
            if hit:
                self._save()
            return bool(hit)

    def revoke_all(self, keep: str | None = None) -> int:
        """Отключает все сессии (кроме `keep`) и старые общие cookie."""
        with self._lock:
            d = self._data()
            gone = [k for k in d if k != keep]
            for k in gone:
                d.pop(k, None)
            self._save()
            self.db.kv_set(LEGACY_KEY, True)
            return len(gone)
