package.path = "koreader/homehubcalendar.koplugin/?.lua;" .. package.path
local Data = require("homehub_data")
local Cache = require("homehub_cache")
local start = "2026-12-28"
local function payload(first, span)
    local result = { generated = "2026-12-31T23:59:30+05:00", days = {},
        people = { a = { name = "Анна" }, b = { name = "Борис" } } }
    for i = 1, span do
        result.days[i] = { date = Data.offset(first, i - 1), events = {} }
    end
    result.days[1].events = {
        { title = "Ёлка на ПЛОЩАДИ", people = { "a", "b" } },
        { title = "Скрыто", people = { "b" } },
    }
    return result
end
local weeks = assert(Cache.parse(payload(start, 42), start, 42))
assert(weeks["2027-02-01"].days[7].date == "2027-02-07")
local invalid = payload(start, 42)
invalid.days[36].date = start
assert(not Cache.parse(invalid, start, 42))
assert(not Cache.parse(payload(start, 7), start, 42))
local settings = { week_schedules = weeks, widget_token = "test", hidden_people = { b = true } }
function settings:readSetting(k) return self[k] end
function settings:saveSetting(k,v) self[k]=v end
function settings:flush() end
local days = Cache.days(settings)
assert(#days[start].events == 1 and #weeks[start].days[1].events == 2)
assert(#Cache.search(days, "ёлка на площади") == 1 and #Cache.search(days, "скрыто") == 0)
for i = 1, 16 do
    local date = Data.offset(start, -7*i)
    Cache.merge(weeks, Cache.parse(payload(date, 7), date, 7), date)
    assert(weeks[date])
end
local count = 0
for _ in pairs(weeks) do count = count + 1 end
assert(count == 12)

local rotation, scheduled, fetched = 1, nil, nil
local screen = { DEVICE_ROTATED_UPRIGHT = 0, DEVICE_ROTATED_CLOCKWISE = 1 }
function screen:getRotationMode() return rotation end
function screen:getWidth() return rotation == 0 and 900 or 1200 end
function screen:getHeight() return rotation == 0 and 1200 or 900 end
local ui = {}
function ui:show() end
function ui:close(v) if v.close_callback then v.close_callback() end end
function ui:broadcastEvent(r) rotation = r end
function ui:scheduleIn(delay, callback) assert(not scheduled and delay > 0); scheduled = callback end
function ui:unschedule(callback) assert(callback == scheduled); scheduled = nil end
for _, module in ipairs({"datastorage","dispatcher","ui/widget/infomessage","ui/widget/inputdialog","luasettings","mime"}) do
    package.loaded[module] = {}
end
local widget = { extend = function(_, def) return def end, new = function(_, obj) return obj end }
package.loaded["ui/widget/container/widgetcontainer"] = widget
package.loaded["ui/widget/textviewer"] = widget
package.loaded["homehub_page"] = widget
package.loaded["device"] = { screen = screen }
package.loaded["ui/uimanager"] = ui
package.loaded["ui/event"] = { new = function(_, _, r) return r end }
package.loaded["ui/network/manager"] = {
    isConnected = function() return true end, runWhenConnected = function(_, fn) fn() end,
}
package.loaded.json = { decode = function(v) return v end }
package.loaded.homehub_network = { fetch = function(_, _, first, span)
    fetched = { first, span }
    return payload(first or start, span)
end }
local plugin = dofile("koreader/homehubcalendar.koplugin/main.lua")
plugin.path, plugin.settings = "", settings
local date = "2026-12-31"
function plugin:today() return date end
Data.today = function() return date end
plugin:showDay()
assert(rotation == 0 and plugin.viewer.mode == "day")
plugin.viewer.set_mode("month")
assert(fetched[1] == "2026-11-30" and fetched[2] == 42)
plugin:refresh(date, false, 42, false, true)
assert(fetched[1] == start and settings.week_schedules["2027-01-25"])
plugin:toggleRotation(date)
assert(rotation == 1 and plugin.viewer.mode == "month")
plugin.mode = "desk"
plugin:showDay()
assert(scheduled)
plugin:onSuspend()
assert(not scheduled)
date = "2027-01-01"
plugin:onResume()
assert(plugin.date == date and scheduled and fetched[2] == 7)
plugin:leaveCalendar()
assert(not scheduled and rotation == 1 and not plugin.viewer)
print("OK: 42 days, cache, search, orientation and desk lifecycle")
