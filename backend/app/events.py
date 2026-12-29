"""Сборка ленты событий: разворачивание → привязка к людям → склейка дублей."""
from __future__ import annotations

import hashlib
import logging
import re
import threading
from datetime import date, datetime, time as dtime, timedelta
from zoneinfo import ZoneInfo

from . import absences, changes, escorts, live, offline, outlook, routing, school
from .db import Database
from .expand import expand_ics

log = logging.getLogger(__name__)

ESCORT_DEFAULTS = {"before_minutes": 30, "after_minutes": 30, "home_words": "дома", "home_address": "",
                   "travel_buffer": 5, "places": [], "show_duties": False,
                   "map_travel": False, "map_home": ""}

UNASSIGNED = "_unassigned"


# Приставки, которые почта и календари добавляют при пересылке и ответах на приглашения («Fwd: Планёрка»).
_PREFIX_RE = re.compile(
    r"^\s*(?:(?:fwd?|re|пересл\w*|приглашение|обновлённое приглашение|обновленное приглашение|invitation|updated invitation|"
    r"updated|обновлено|accepted|принято|tentative|предварительно|declined|отклонено)\s*[:\-–—]\s*)+", re.I)


def _norm_title(t: str) -> str:
    t = _PREFIX_RE.sub("", t or "")
    return re.sub(r"\s+", " ", re.sub(r"[^\w\s]", "", t.lower())).strip()


def _event_id(*parts: str) -> str:
    return hashlib.sha1("|".join(parts).encode()).hexdigest()[:16]


def _in_range(e: dict, start: datetime, end: datetime) -> bool:
    if e["all_day"]:
        s = datetime.fromisoformat(e["start"]).replace(tzinfo=start.tzinfo)
        en = datetime.fromisoformat(e["end"]).replace(tzinfo=start.tzinfo)
    else:
        s, en = datetime.fromisoformat(e["start"]), datetime.fromisoformat(e["end"])
    return s < end and (en > start or (en == s and s >= start))


def visible_in_calendars(event: dict, excluded: set[str]) -> bool:
    """Событие скрывается, только когда скрыты все его календари."""
    calendars = event.get("calendars")
    return not calendars or any(key not in excluded for key in calendars)


class EventService:
    def __init__(self, db: Database, tz: ZoneInfo, fuzzy_dedup: bool = True, respect_event_class: bool = False):
        self.db = db
        # Яндекс помечает CLASS:PRIVATE почти все события собственных календарей,
        # поэтому по умолчанию детали скрывает только флаг календаря «только занят».
        self.respect_event_class = respect_event_class
        self.tz = tz
        self.fuzzy_dedup = fuzzy_dedup
        self._cache: dict[tuple, list[dict]] = {}
        self._lock = threading.Lock()
        self._wide: tuple[date, list[dict]] | None = None   # лента на большое окно вокруг сегодняшнего дня
        self._wide_lock = threading.Lock()
        self._narrow_lock = threading.Lock()   # после сброса кэша экран шлёт 5–6 запросов разом — считаем по очереди, а не наперегонки
        self._cache_gen = 0
        self._refresh_pending = False
        self._refreshing = False
        self._warm_timer: threading.Timer | None = None
        self._diff_base: list[dict] | None = None   # прошлая сборка окна — для журнала «что изменилось» (changes.py)

    def _invalidate_countdown(self) -> None:
        from . import countdown
        countdown.invalidate()

    def invalidate(self) -> None:
        with self._lock:
            self._cache.clear()
            self._wide = None
            self._cache_gen += 1
        self._invalidate_countdown()
        live.bump()

    def refresh(self) -> None:
        """Данные изменились в фоне (синхронизация, карта): новая лента собирается в отдельном потоке,
        а экраны всё это время получают прежнюю — никто не ждёт. Нет готовой ленты — обычный сброс."""
        today = datetime.now(self.tz).date()
        with self._lock:
            if not (self._wide and self._wide[0] == today):
                cold = True
            else:
                cold = False
                self._refresh_pending = True
                start = not self._refreshing
                self._refreshing = True
        if cold:
            self.invalidate()
            self._schedule_warm(0.2)
        elif start:
            threading.Thread(target=self._refresh_loop, daemon=True).start()

    def _refresh_loop(self) -> None:
        while True:
            with self._lock:
                if not self._refresh_pending:
                    self._refreshing = False
                    return
                self._refresh_pending = False
                gen = self._cache_gen
            try:
                today = datetime.now(self.tz).date()
                t0 = datetime.combine(today, dtime(0), self.tz)
                with self._wide_lock:
                    evs = self._compose(t0 - timedelta(days=self.WIDE_BACK + 1), t0 + timedelta(days=self.WIDE_FWD + 1), track=True)
            except Exception:  # noqa: BLE001 — не получилось собрать: пусть следующий запрос соберёт сам
                with self._lock:
                    self._refreshing = False
                self.invalidate()
                return
            swapped = False
            with self._lock:
                if gen == self._cache_gen:          # за время сборки не было ручной правки
                    self._wide = (today, evs)
                    self._cache.clear()
                    swapped = True
            if swapped:
                self._invalidate_countdown()
                live.bump()

    def _schedule_warm(self, delay: float = 1.5) -> None:
        """Сборка ленты окна чуть позже: сначала пусть ответят запросы открытого экрана."""
        with self._lock:
            if self._warm_timer and self._warm_timer.is_alive():
                return
            self._warm_timer = threading.Timer(delay, self._warm_safe)
            self._warm_timer.daemon = True
            self._warm_timer.start()

    def _warm_safe(self) -> None:
        try:
            self.warm()
        except Exception:  # noqa: BLE001
            pass

    WIDE_BACK, WIDE_FWD = 45, 120   # дней назад и вперёд: покрывает неделю, месяц, ленту и ближайшие планы

    def _in_wide(self, start: datetime, end: datetime) -> bool:
        today = datetime.combine(datetime.now(self.tz).date(), dtime(0), self.tz)
        return start >= today - timedelta(days=self.WIDE_BACK) and end <= today + timedelta(days=self.WIDE_FWD)

    def _wide_ready(self) -> list[dict] | None:
        """Готовая лента окна или None (сборку запускает вызывающий уже после ответа — иначе потоки спорят за процессор)."""
        today = datetime.now(self.tz).date()
        with self._lock:
            if self._wide and self._wide[0] == today:
                return self._wide[1]
        return None

    def warm(self) -> None:
        self._wide_events()

    def _wide_events(self) -> list[dict]:
        """Одна готовая лента на всё окно: любой обычный запрос диапазона берёт срез, а не разбирает календари заново."""
        today = datetime.now(self.tz).date()
        with self._lock:
            if self._wide and self._wide[0] == today:
                return self._wide[1]
        with self._wide_lock:                       # параллельные запросы ждут одну сборку
            with self._lock:
                if self._wide and self._wide[0] == today:
                    return self._wide[1]
                gen = self._cache_gen
            t0 = datetime.combine(today, dtime(0), self.tz)
            evs = self._compose(t0 - timedelta(days=self.WIDE_BACK + 1), t0 + timedelta(days=self.WIDE_FWD + 1), track=True)
            with self._lock:
                if gen == self._cache_gen:          # пока собирали, данные могли измениться
                    self._wide = (today, evs)
            return evs

    def events(self, start: datetime, end: datetime) -> list[dict]:
        key = (start.isoformat(), end.isoformat())
        with self._lock:
            if key in self._cache:
                return self._cache[key]
        wide = self._wide_ready() if self._in_wide(start, end) else None
        if wide is not None:
            result = [e for e in wide if _in_range(e, start, end)]
        else:
            # Ленты окна ещё нет (после правки или запуска) — считаем только нужные дни, большую собираем чуть позже.
            # По одному: одинаковый запрос дождётся готового ответа, разные не делят процессор.
            with self._narrow_lock:
                with self._lock:
                    if key in self._cache:
                        return self._cache[key]
                    gen = self._cache_gen
                wide = self._wide_ready() if self._in_wide(start, end) else None
                if wide is None:
                    # Строим с запасом в сутки: конфликты поездок зависят от соседних событий.
                    wide = self._compose(start - timedelta(days=1), end + timedelta(days=1))
                result = [e for e in wide if _in_range(e, start, end)]
                with self._lock:
                    if gen == self._cache_gen:
                        self._cache[key] = result
            if self._in_wide(start, end):
                self._schedule_warm()
            return result
        with self._lock:
            if len(self._cache) > 64:
                self._cache.clear()
            self._cache[key] = result
        return result

    def _compose(self, start: datetime, end: datetime, track: bool = False) -> list[dict]:
        hidden_outlook: set[tuple[str, str]] = set()
        wide = self._build(start, end, cache=track, hidden_outlook=hidden_outlook)
        if track:
            self._track_changes(wide, hidden_outlook)
        hide = school.hidden_filter(self.db)   # во время каникул школьные события не показываем
        if hide:
            wide = [e for e in wide if not hide(e)]
        people = {p["id"]: p for p in self.db.list_people()}
        absent_items = absences.load(self.db)
        absences.mark(wide, absent_items, {pid for pid, p in people.items() if p.get("needs_escort")})   # до поездок и конфликтов
        cfg = self.escort_settings()
        escorts.annotate(wide, people, self.db.escorts(), cfg["before_minutes"], cfg["after_minutes"],
                         [w.strip() for w in str(cfg.get("home_words") or "").split(",") if w.strip()],
                         str(cfg.get("home_address") or "").strip(),
                         templates=self.db.templates(), places=cfg.get("places") or [],
                         travel_buffer=int(cfg.get("travel_buffer") or 0), routes=self.routes(cfg),
                         away=absences.away(absent_items) if absent_items else None)
        self._apply_colors(wide)
        counts = self.db.event_file_counts()
        if counts:
            for e in wide:
                n = counts.get(e.get("uid"))
                if n and not e.get("private"):
                    e["files"] = n
        # Поездки и «все вместе» — в календари взрослых.
        wide += escorts.add_to_adults(wide, people)
        wide.sort(key=lambda e: (e["start"][:10], not e["all_day"], e["start"], e["title"]))
        return wide

    def _track_changes(self, built: list[dict], hidden_outlook=frozenset()) -> None:
        """Сравнить сборку окна с прошлой и записать изменения (до фильтров каникул/«болеет»/поездок)."""
        snap = [{k: e.get(k) for k in ("id", "uid", "start", "end", "title", "location", "all_day", "people", "calendars",
                                        "private", "duty")}
                for e in built]
        cals = self.db.list_calendars()
        # Что видно: скрыть/показать календарь или человека, подключить подписку, сделать календарь личным —
        # это настройки, а не изменения событий: такая сборка становится новой точкой отсчёта.
        meta = (frozenset(c["key"] for c in cals if not c.get("hidden")),
                frozenset(c["key"] for c in cals if c.get("private")),
                frozenset(c["key"] for c in cals if c["remote_id"] == "feed"
                          and outlook.options(self.db, c["key"])["mode"] == "hide"),
                frozenset(p["id"] for p in self.db.list_people() if not p.get("hidden")))
        prev_hidden = getattr(self, "_hidden_outlook", set())
        # Другая копия той же встречи остаётся видимой и участвует в журнале.
        if hidden_outlook:
            hidden_outlook = hidden_outlook.difference((e["uid"], e["start"]) for e in snap)
        self._hidden_outlook = hidden_outlook
        prev, self._diff_base = self._diff_base, snap
        prev_meta, self._diff_meta = getattr(self, "_diff_meta", None), meta
        # Первая сборка; всё пропало (сбой загрузки); с пустой ленты сразу пачка (первая загрузка календарей
        # после запуска); другие настройки видимости — не изменения, а новая точка отсчёта.
        if prev is None or not snap or (not prev and len(snap) > changes.MASS) or prev_meta != meta:
            return
        try:
            # Переход BUSY ↔ TENTATIVE при скрытии не означает отмену или создание.
            hidden = hidden_outlook | prev_hidden
            if hidden:
                prev = [e for e in prev if (e["uid"], e["start"]) not in hidden]
                snap = [e for e in snap if (e["uid"], e["start"]) not in hidden]
            found = changes.diff(prev, snap, datetime.now(self.tz))
            if found:
                names = {c["key"]: c.get("name") or c["key"] for c in self.db.list_calendars()}
                changes.record(self.db, found, self.tz, names)
        except Exception:  # noqa: BLE001 — журнал не должен ломать ленту
            log.exception("Журнал изменений")

    def routes(self, cfg: dict | None = None) -> dict[str, int]:
        """Время по карте до мест событий (из кэша), если включено в настройках поездок."""
        cfg = cfg or self.escort_settings()
        home = str(cfg.get("map_home") or "").strip()
        return routing.cached(self.db, home) if cfg.get("map_travel") and home else {}

    def shared_color(self) -> str | None:
        value, _ = self.db.kv_get("settings:shared_color")
        return value if isinstance(value, str) and value else None

    def _apply_colors(self, evs: list[dict]) -> None:
        """Свой цвет события (по UID) важнее цвета общих встреч; общие — встречи с двумя и более людьми."""
        own, _ = self.db.kv_get("event_colors")
        own = own or {}
        stars, _ = self.db.kv_get("event_stars")
        stars = stars or {}
        shared = self.shared_color()
        icons = self.db.kv_get("event_icons")[0] or {}
        icon_titles = self.db.kv_get("icon_titles")[0] or {}
        for e in evs:
            if e.get("uid") in stars:
                e["star"] = True
            # Свой значок (карточка события): по UID, иначе по названию; личные («Занят») — без значка.
            if not e.get("private") and not e.get("birthday"):
                ic = icons.get(e.get("uid"))
                if ic is None and icon_titles:
                    ic = icon_titles.get(" ".join((e.get("title") or "").lower().replace("ё", "е").split()))
                if ic is not None:
                    e["icon"] = ic
            c = own.get(e.get("uid"))
            if not c and shared and len([p for p in e["people"] if not p.startswith("_")]) > 1:
                c = shared
            if c:
                e["color"] = c

    def escort_settings(self) -> dict:
        value, _ = self.db.kv_get("settings:escort")
        return {**ESCORT_DEFAULTS, **(value or {})}

    def visible(self, evs: list[dict]) -> list[dict]:
        """Что показывать людям: поездки («Отвезти …») отдельными событиями — только если включено в настройках.
        По умолчанию они уже видны на самом событии (→ кто / ← кто), поэтому отдельная копия — дубль.
        Напоминания, свободное время и конфликты работают с полным списком (events()), не с этим."""
        if self.escort_settings().get("show_duties"):
            return evs
        return [e for e in evs if not e.get("duty")]

    def _build(self, start: datetime, end: datetime, cache: bool = False,
               hidden_outlook: set[tuple[str, str]] | None = None) -> list[dict]:
        people = {p["id"]: p for p in self.db.list_people()}
        raw: list[dict] = []
        overrides = self.db.event_people()
        for cal in self.db.list_calendars():
            if cal["hidden"]:
                continue
            owners = [pid for pid in cal["people"] if pid in people]
            pref = outlook.options(self.db, cal["key"]) if cal["remote_id"] == "feed" else None
            for ics in self.db.objects_for(cal["key"]):
                for occ in expand_ics(ics, start, end, self.tz, cache=cache):
                    d = occ.to_dict()
                    if d.pop("outlook_tentative") and pref:
                        if pref["mode"] == "hide":
                            if hidden_outlook is not None:
                                hidden_outlook.add((d["uid"], d["start"]))
                            continue
                        d["_outlook"] = pref
                        d["tentative"] = pref["mode"] == "highlight"
                    if not d.get("recurring") and offline.single(ics):
                        d["revision"] = offline.version(cal["key"], ics, overrides.get(d["uid"]))
                    d["calendar"] = cal["key"]
                    d["owners"] = owners
                    d["cal_private"] = bool(cal["private"])
                    raw.append(d)
        return self._merge(raw, people, overrides)

    def _merge(self, raw: list[dict], people: dict[str, dict] | None = None,
               overrides: dict[str, list[str]] | None = None) -> list[dict]:
        """Склейка дублей и определение, чьё это событие.

        Склейка:
        1) точная — одинаковые UID и время начала (приглашение, которое лежит
           в календарях нескольких людей);
        2) нечёткая (dedup.fuzzy) — одинаковые название, начало и конец в разных
           календарях (событие скопировали вручную).

        Чьё событие (по приоритету):
        1) участники, выбранные вручную в карточке события (по UID, на все повторы);
        2) иначе владельцы всех календарей, где лежит событие,
           плюс люди, чьи слова автопривязки встречаются в названии.
        Скрытые люди убираются; событие без людей попадает в «Без владельца».
        """
        people = people or {}
        overrides = overrides or {}
        keywords = {
            pid: [w.strip().lower() for w in (p.get("keywords") or "").split(",") if w.strip()]
            for pid, p in people.items()
        }

        merged: dict[str, dict] = {}
        for e in raw:
            k = _event_id("uid", e["uid"], e["start"])
            merged.setdefault(k, {**e, "owners": [], "calendars": [], "uids": [], "_priv": [], "_copies": []})
            m = merged[k]
            m["_copies"].append((e["owners"], e.get("_outlook"), e.get("tentative", False)))
            m["owners"] += e["owners"]
            m["calendars"].append(e["calendar"])
            m["uids"].append(e["uid"])
            m["_priv"].append(e["cal_private"] or (self.respect_event_class and e["private"]))

        if self.fuzzy_dedup:
            by_sig: dict[tuple, str] = {}
            for k in list(merged):
                m = merged[k]
                sig = (_norm_title(m["title"]), m["start"], m["end"])
                if sig in by_sig and not set(merged[by_sig[sig]]["calendars"]) & set(m["calendars"]):
                    target = merged[by_sig[sig]]
                    if _PREFIX_RE.match(target["title"]) and not _PREFIX_RE.match(m["title"]):
                        target["title"] = m["title"]   # показываем название без «Fwd:» и т.п.
                    for f in ("owners", "calendars", "uids", "_priv", "_copies"):
                        target[f] += m[f]
                    del merged[k]
                else:
                    by_sig.setdefault(sig, k)

        out = []
        for k, m in merged.items():
            uids = list(dict.fromkeys(m.pop("uids")))
            override = next((overrides[u] for u in uids if u in overrides), None)
            if override is not None:
                assigned = list(override)
            else:
                title = m["title"].lower()
                auto = [pid for pid, words in keywords.items() if any(w in title for w in words)]
                assigned = list(m["owners"]) + auto
            assigned = [pid for pid in dict.fromkeys(assigned) if pid in people]
            visible = [pid for pid in assigned if not people[pid].get("hidden")]
            if assigned and not visible:
                continue  # событие только скрытых людей
            m["people"] = visible or [UNASSIGNED]
            m["people_override"] = override is not None
            m.pop("_outlook", None)
            copies = m.pop("_copies")
            # Статус источника сохраняется даже в режиме «Показывать все».
            tentative = [key for key, (_, pref, _) in zip(m["calendars"], copies) if pref]
            if tentative:
                m["tentative_calendars"] = list(dict.fromkeys(tentative))
            outlook.combine(m, copies)

            # Событие приватно, только если оно приватно во всех копиях.
            private = all(m.pop("_priv"))
            for f in ("cal_private", "calendar", "owners"):
                m.pop(f, None)
            m["calendars"] = list(dict.fromkeys(m["calendars"]))
            m["id"] = k
            m["private"] = private
            if private or len(m["calendars"]) != 1:
                m.pop("revision", None)
            if private:
                m.update(title="Занят", location="", description="", url="", attendees=[])
            out.append(m)
        out.sort(key=lambda e: (e["start"][:10], not e["all_day"], e["start"], e["title"]))
        return out
