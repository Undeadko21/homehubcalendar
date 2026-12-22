-- Запуск из корня проекта: lua koreader/tests/test_lists.lua
package.path = "koreader/homehubcalendar.koplugin/?.lua;" .. package.path
local token = "kl1." .. string.rep("a", 32)
local sent, code, body, payload = {}, 200, "ok", {}
local http = {}
function http.request(opts)
    sent[#sent + 1] = opts
    assert(opts.redirect == false)
    if code == 0 then return nil, "offline" end
    if not opts.sink(body) then return nil, "oversize" end
    return 1, code
end
package.loaded["socket.http"] = http
package.loaded.socket, package.loaded.ssl = {}, {}
package.loaded.ltn12 = { source = { string = function(text) return function() return text end end } }
local operation
package.loaded.json = {
    decode = function(str) assert(str == "ok") return payload end,
    encode = function(op) operation = op return "demo" end,
}
local network = require("homehub_network")
assert(network.fetch("read", "ca"))
assert(sent[1].url:match("days=7&week=true$") and sent[1].headers["X-Widget-Token"] == "read")
assert(not sent[1].headers["X-Kindle-Token"])
body = string.rep("x", 600000)
assert(not network.fetch("read", "ca"))
assert(network.fetch("read", "ca", "2026-12-21", 42))
assert(sent[3].url:match("days=42&week=true&kindle=true&date_from=2026%-12%-21$"))
body = "ok"
local current, entry
local widget = { new = function(_, def)
    def.onShowKeyboard = function() end
    def.getInputText = function() return entry end
    return def
end }
for _, name in ipairs({"buttondialog", "infomessage", "inputdialog"}) do
    package.loaded["ui/widget/" .. name] = widget
end
package.loaded.device = { screen = { getWidth = function() return 600 end, getHeight = function() return 800 end } }
package.loaded["ui/network/manager"] = { runWhenConnected = function(_, f) f() end }
package.loaded["ui/uimanager"] = {
    show = function(_, dialog) current = dialog end,
    close = function() current = nil end,
}
local settings = { file = "/unavailable/mock", widget_token = "read" }
function settings:readSetting(k) return self[k] end
function settings:delSetting(k) self[k] = nil end
function settings:saveSetting(k, v) self[k] = v end
local disk = {}
package.loaded.luasettings = { open = function()
    return {readSetting = function(_, k) return disk[k] end}
end }
function settings:flush()
    if self.failed then return false end
    disk.lists_token, disk.lists_pending = self.lists_token, self.lists_pending
end
local hub = { settings = settings, path = "/unavailable" }
local lists = require("homehub_lists")
local function tap(i, j) current.buttons[i][j or 1].callback() end
lists.open(hub)
tap(1)
entry = "hhc1.invalid"
tap(1, 2)
assert(#sent == 3 and not settings.lists_token)
payload = { lists = {{ id = 5, name = "Покупки", items = {{ id = 42, text = "Хлеб", done = false }} }} }
lists.connect(hub)
entry = token
tap(1, 2)
assert(settings.lists_token == token and settings.widget_token == "read")
assert(sent[4].method == "GET" and sent[4].headers["X-Kindle-Token"] == token)
assert(not sent[4].headers["X-Widget-Token"] and sent[4].url:match("/api/kindle/lists$"))
tap(1)
tap(2)
assert(operation.item_id == 42 and operation.done and not operation.text)
assert(sent[5].method == "POST" and sent[5].source() == "demo")
tap(1)
code, entry = 0, " Молоко "
tap(1, 2)
assert(operation.text == "Молоко" and operation.list_id == 5)
local id = operation.request_id
assert(#id == 32 and settings.lists_pending.action.request_id == id)
code = 200
lists.open(hub)
tap(1)
assert(operation.request_id == id and not settings.lists_pending)
code = 401
lists.open(hub)
assert(not settings.lists_token and settings.widget_token == "read")
code = 200
settings.failed = true
lists.connect(hub)
entry = token
tap(1, 2)
assert(not hub.settings:readSetting("lists_token") and current.text:find("Не удалось сохранить"))
print("KOReader lists OK")
