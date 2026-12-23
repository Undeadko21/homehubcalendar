-- Запуск из корня проекта: lua koreader/tests/test_data.lua
package.path = "koreader/homehubcalendar.koplugin/?.lua;" .. package.path

local Data = require("homehub_data")
local token = string.rep("a", 32)
local encode_test = function(encoded)
    assert(encoded == "a+8=")
    return "payload"
end
local function pairing(decoded)
    assert(decoded == "payload")
    return { s = Data.origin, w = token, k = "unused", t = "unused" }
end

assert(Data.token("  " .. token .. "\n") == token)
assert(Data.token("hhc1.a-8", encode_test, pairing) == token)
assert(not Data.token("hhc1.a-8", encode_test, function()
    return { s = "https://example.org", w = token }
end))
assert(not Data.token("hhc1.a-8", encode_test, function()
    return { s = Data.origin, t = token }
end))
assert(not Data.token("hhc1.invalid!", encode_test, pairing))

local cache = assert(Data.normalize {
    generated = "2026-11-24T09:12:00+05:00",
    days = {
        { date = "2026-11-24", events = {
            { title = " Школа\n7 ", time = "08:00–13:00", who = "Маша", note = "→ Папа  ← Мама" },
            { title = false },
        } },
        { date = "2026-11-25", events = {} },
    },
})
assert(Data.eventLabel(cache.days[1].events[1]) == "Школа 7")
cache.days[1].events[1].tentative = true
local restored = assert(Data.normalize(assert(Data.normalize(cache))))
assert(Data.eventLabel(restored.days[1].events[1]) == "[?] Школа 7")
assert(Data.render(restored, 1, nil, "2026-11-24"):find("[?] Школа 7", 1, true))
assert(not Data.normalize { generated = cache.generated, days = { cache.days[1] } })
assert(#cache.days[1].events == 1)
assert(cache.days[1].events[1].title == "Школа 7")
assert(cache.days[1].events[1].note == "Отвезти: Папа  Забрать: Мама")
assert(Data.render(cache, 1, nil, "2026-11-24"):find("Сегодня", 1, true))
assert(Data.render(cache, 2, nil, "2026-11-25"):find("Сегодня", 1, true))
assert(Data.today(cache.generated, 0) == "1970-01-01")
assert(Data.today("1970-01-01T00:00:00-05:00", 0) == "1969-12-31")
local stale = Data.render(cache, 2, "Нет Wi-Fi.", "2026-11-26")
assert(stale:find("25.11.2026", 1, true) and stale:find("09:12", 1, true))
assert(stale:find("Показано сохранённое расписание.", 1, true))
assert(stale:find("На этот день событий нет.", 1, true))
assert(not stale:find("Завтра", 1, true))
local number, month, weekday = Data.dayHeading("2026-11-25")
assert(number == "25" and month == "ноября 2026" and weekday == "Среда")
assert(Data.isTripNote(cache.days[1].events[1].note))
assert(not Data.isTripNote("все вместе"))
print("KOReader: подключение, формат сводки и отображение старого расписания проверены.")

assert(Data.weekStart("2026-11-29") == "2026-11-23")
assert(Data.weekStart("2027-01-01") == "2026-12-28")
assert(Data.offset("2026-02-29", 0) == nil)
assert(Data.offset("2028-02-28", 1) == "2028-02-29")
assert(Data.weekHeading("2026-11-23") == "23–29 ноября")
assert(Data.weekHeading("2026-12-28") == "28 декабря – 3 января")
local week, selected = Data.weekView(cache, "2026-11-24")
assert(#week.days == 7 and selected == 2)
assert(week.days[1].unavailable and not week.days[2].unavailable)
assert(Data.render(week, 1):find("Расписание не загружено", 1, true))
assert(not Data.normalize { generated = cache.generated, days = {cache.days[2], cache.days[1]} })
print("KOReader: начало недели, переход месяца и года, старый кэш и пустые дни проверены.")

local snapshot = assert(Data.normalize {
    generated = cache.generated,
    calendars = { { key = "a", name = "Работа" }, { key = "b", name = "Семья" }, false },
    days = {
        { date = "2026-11-24", events = {
            { title = "Встреча", calendars = { "a" } },
            { title = "Ужин", calendars = { "a", "b" } },
            { title = "Праздник" },
        } },
        cache.days[2],
    },
})
assert(#snapshot.calendars == 2 and snapshot.calendars[2].name == "Семья")
local filtered = Data.normalize(snapshot, { a = true })
local agenda = Data.weekView(filtered, "2026-11-24").days[2].events
assert(#agenda == 2 and agenda[1].title == "Ужин")
local both = Data.normalize(snapshot, { a = true, b = true })
assert(#both.days[1].events == 1 and both.days[1].events[1].title == "Праздник")
assert(#Data.normalize(snapshot, {}).days[1].events == 3)
assert(#Data.normalize(cache, { a = true }).days[1].events == 1)
print("KOReader: локальный выбор, объединённые события и полный кеш проверены.")

-- Минимальная имитация KOReader без доступа к сети или файлам пользователя.
local settings = { schedule = snapshot, widget_token = token, week_schedules = { week = snapshot } }
function settings:readSetting(key) return self[key] end
function settings:saveSetting(key, value) self[key] = value end
function settings:delSetting(key) self[key] = nil end
function settings:flush() self.writes = (self.writes or 0) + 1 end
for _, module in ipairs({
    "ui/widget/buttondialog", "datastorage", "dispatcher", "ui/event", "device", "ui/widget/infomessage",
    "ui/widget/inputdialog", "ui/network/manager", "ui/uimanager", "json", "mime",
}) do package.loaded[module] = {} end
local widget = { extend = function(_, def) return def end }
package.loaded["ui/widget/container/widgetcontainer"] = widget
package.loaded["ui/widget/textviewer"] = widget
package.loaded.luasettings = { open = function() return settings end }
local plugin = dofile("koreader/homehubcalendar.koplugin/main.lua")
plugin.settings = settings
local menu = plugin:calendarMenu()
assert(menu[1].checked_func() and menu[2].checked_func())
menu[1].callback()
assert(not plugin:calendarMenu()[1].checked_func() and menu[2].checked_func())
assert(settings.writes == 1 and #settings.schedule.days[1].events == 3)
assert(plugin:saveConnection(token) and settings.hidden_calendars.a)
local remove = os.remove
os.remove = function() end
settings.file = "mock"
settings.lists_token, settings.lists_pending = "mock", {}
assert(plugin:saveConnection(string.rep("b", 32)))
os.remove = remove
assert(not settings.lists_token and not settings.lists_pending)
assert(not settings.hidden_calendars and not settings.schedule and not settings.week_schedules)
print("KOReader: выбор в меню, сохранение и смена подключения проверены.")
