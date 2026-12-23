local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local Screen = require("device").screen
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local LuaSettings = require("luasettings")
local NetworkMgr = require("ui/network/manager")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local json = require("json")
local mime = require("mime")
local Data = require("homehub_data")

local Cache = require("homehub_cache")
local VERSION = "0.5.2"
local CONNECT_FILE = "/homehubcalendar-connect.txt"

local FallbackViewer = TextViewer:extend {}

function FallbackViewer:onCloseWidget()
    TextViewer.onCloseWidget(self)
    if self.close_callback then self.close_callback() end
end

local HomeHub = WidgetContainer:extend {
    name = "homehubcalendar",
    is_doc_only = false,
}

function HomeHub:init()
    self.settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/homehubcalendar.lua")
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
end

function HomeHub:onDispatcherRegisterActions()
    Dispatcher:registerAction("homehubcalendar_open", {
        category = "none",
        event = "OpenHomeHubCalendar",
        title = "Календарь",
        general = true,
    })
end

function HomeHub:onOpenHomeHubCalendar()
    self:showDay()
    return true
end

function HomeHub:addToMainMenu(menu_items)
    menu_items.homehubcalendar = {
        text = "Домашний календарь",
        sorting_hint = "tools",
        sub_item_table = {
            { text = "Открыть расписание", callback = function() self:showDay() end },
            { text = "Настольный режим", callback = function() self.mode = "desk"; self:showDay() end },
            { text = "Дела и покупки", callback = function() require("homehub_lists").open(self) end },
            { text = "Подключить списки", callback = function() require("homehub_lists").connect(self) end },
            { text = "Код списков с USB", callback = function() require("homehub_lists").import(self) end },
            { text = "Отключить списки", callback = function() require("homehub_lists").disconnect(self) end },
            {
                text = "Календари на этом Kindle",
                sub_item_table_func = function() return self:calendarMenu() end,
            },
            { text = "Подключить календарь", callback = function() self:connectCalendar() end },
            { text = "Импортировать код с USB", callback = function() self:importConnection() end },
        },
    }
end

local function notice(text)
    UIManager:show(InfoMessage:new { text = text })
end

function HomeHub:calendarMenu()
    local snapshot = Data.normalize(self.settings:readSetting("schedule"))
    local hidden = self.settings:readSetting("hidden_calendars") or {}
    local items = {}
    for _, cal in ipairs(snapshot and snapshot.calendars or {}) do
        local key = cal.key
        items[#items + 1] = {
            text = cal.name,
            checked_func = function() return not hidden[key] end,
            keep_menu_open = true,
            callback = function()
                if hidden[key] then hidden[key] = nil else hidden[key] = true end
                self.settings:saveSetting("hidden_calendars", hidden)
                self.settings:flush()
            end,
        }
    end
    if #items == 0 then
        items[1] = { text = "Обновите расписание для загрузки календарей", enabled = false }
    end
    return items
end

function HomeHub:saveConnection(input)
    local token, message = Data.token(input, mime.unb64, json.decode)
    if not token then
        notice(message)
        return false
    end
    local changed = token ~= self.settings:readSetting("widget_token")
    if changed then
        self.settings:delSetting("schedule")
        self.settings:delSetting("week_schedules")
        self.settings:delSetting("hidden_calendars")
        self.settings:delSetting("hidden_people")
        if self.settings:readSetting("widget_token") then require("homehub_lists").clear(self) end
    end
    self.settings:saveSetting("widget_token", token)
    self.settings:flush()
    local saved = LuaSettings:open(self.settings.file)
    if saved:readSetting("widget_token") ~= token then
        self.settings = saved
        notice("Не удалось сохранить подключение.")
        return false
    end
    if changed then os.remove(self.settings.file .. ".old") end
    return true
end

function HomeHub:importConnection()
    local path = self.path .. CONNECT_FILE
    local file = io.open(path, "rb")
    if not file then
        notice("Положите homehubcalendar-connect.txt с кодом в папку плагина через USB.")
        return
    end
    local input = file:read(8201)
    file:close()
    if not input or #input > 8200 then
        notice("Файл пуст или слишком большой.")
        return
    end
    if not self:saveConnection(input) then return end
    self:showDay()
    if not os.remove(path) then
        notice("Подключение сохранено. Удалите файл с кодом из папки плагина.")
    end
end

function HomeHub:connectCalendar()
    local dialog
    dialog = InputDialog:new {
        title = "Подключить HomeHubCalendar",
        description = "Вставьте код подключения или токен виджета для homehubcalendar.ru.",
        input_hint = "Код или токен",
        text_type = "password",
        buttons = {{
            { text = "Отмена", callback = function() UIManager:close(dialog) end },
            { text = "Сохранить", is_enter_default = true, callback = function()
                if not self:saveConnection(dialog:getInputText()) then return end
                UIManager:close(dialog)
                self:showDay()
            end },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function HomeHub:cancelTick()
    if self.tick then UIManager:unschedule(self.tick); self.tick = nil end
end

-- Часы обновляются без сетевых запросов. Не закрывать диалоги поверх календаря.
function HomeHub:armDay(immediate)
    local viewer = self.viewer
    if self.sleeping or not viewer or not viewer.clock then return end
    self.tick = function()
        self.tick = nil
        if self.sleeping or self.viewer ~= viewer then return end
        if UIManager:getTopmostVisibleWidget() == viewer then
            local today = self:today()
            local clock = Data.clock((self.settings:readSetting("schedule") or {}).generated)
            local day = viewer.cache.days[viewer.day_index]
            local _, past, active = Data.agenda(day, today, clock, viewer.expanded)
            if viewer.today ~= today or past ~= viewer.past or active ~= viewer.active then
                local date = viewer.today == self.date and today or self.date
                if date ~= self.date then self:showDay(date)
                else self:showDay(date, viewer.status, viewer.page_number, viewer.expanded) end
                return
            end
            viewer.clock:setText(clock)
            UIManager:setDirty(viewer, function() return "ui", require("ui/geometry"):new {
                x = 0, y = 0, w = Screen:getWidth(), h = viewer.body_y,
            } end)
        end
        self:armDay()
    end
    if immediate then self.tick()
    else UIManager:scheduleIn(60 - os.time() % 60, self.tick) end
end

function HomeHub:armDesk()
    self:cancelTick()
    if self.mode == "day" then return self:armDay() end
    if self.mode ~= "desk" or self.sleeping or not self.viewer then return end
    local snapshot = self.settings:readSetting("schedule")
    local instant = snapshot and snapshot.generated
    local delay = (self.settings:readSetting("interval") or 30) * 60
    -- Смена даты по часовому поясу сервера даже без сети.
    if instant then
        local now = os.time()
        if Data.today(instant, now + delay) ~= self:today() then
            local lo, hi = 0, delay
            while hi - lo > 1 do
                local mid = math.floor((lo + hi) / 2)
                if Data.today(instant, now + mid) == self:today() then lo = mid else hi = mid end
            end
            delay = hi
        end
    end
    self.tick = function()
        self.tick = nil
        if not self.viewer or self.mode ~= "desk" or self.sleeping then return end
        local today = self:today()
        if self.settings:readSetting("widget_token") and NetworkMgr:isConnected() then
            self:refresh(today, true, 7, true)
        elseif self.date ~= today then
            self:showDay(today)
        else self:armDesk() end
    end
    UIManager:scheduleIn(delay, self.tick)
end

function HomeHub:onSuspend()
    self.sleeping = true
    self:cancelTick()
end

function HomeHub:onResume()
    self.sleeping = false
    if self.mode == "day" and self.viewer then
        self:cancelTick()
        self:armDay(true)
    end
    if self.mode == "desk" and self.viewer then
        local today = self:today()
        if self.date ~= today then
            self:showDay(today)
            if self.settings:readSetting("widget_token") and NetworkMgr:isConnected() then
                self:refresh(today, true, 7, true)
            end
        else self:armDesk() end
    end
end

function HomeHub:closeViewer()
    self:cancelTick()
    local viewer = self.viewer
    self.viewer = nil
    if viewer then UIManager:close(viewer) end
end

function HomeHub:setRotation(mode)
    if mode ~= Screen:getRotationMode() then
        UIManager:broadcastEvent(Event:new("SetRotationMode", mode))
    end
end

function HomeHub:leaveCalendar()
    self:closeViewer()
    local rotation = self.book_rotation
    self.book_rotation = nil
    self.mode = nil
    if rotation then self:setRotation(rotation) end
end

function HomeHub:toggleRotation(date)
    local landscape = Screen:getWidth() > Screen:getHeight()
    self:closeViewer()
    self:setRotation(landscape and Screen.DEVICE_ROTATED_UPRIGHT or Screen.DEVICE_ROTATED_CLOCKWISE)
    if self.mode == "day" or self.mode == "week" then self.mode = landscape and "day" or "week" end
    self:showDay(date)
end

function HomeHub:today()
    local cache = self.settings:readSetting("schedule")
    return cache and cache.generated and Data.today(cache.generated) or os.date("%Y-%m-%d")
end

function HomeHub:choose(title, entries, first)
    local dialog, rows = nil, {}
    first = first or 1
    local function choice(text, callback)
        return { text = text, callback = function() UIManager:close(dialog); callback(first) end }
    end
    for i = first, math.min(first + 5, #entries) do
        rows[#rows + 1] = { choice(entries[i][1], entries[i][2]) }
    end
    local nav = {}
    if first > 1 then
        nav[#nav + 1] = choice("‹", function() self:choose(title, entries, first - 6) end)
    end
    nav[#nav + 1] = choice("Закрыть", function() end)
    if first + 5 < #entries then
        nav[#nav + 1] = choice("›", function() self:choose(title, entries, first + 6) end)
    end
    rows[#rows + 1] = nav
    dialog = require("ui/widget/buttondialog"):new { title = title, buttons = rows }
    UIManager:show(dialog)
end

function HomeHub:filters(people, first)
    local key = people and "hidden_people" or "hidden_calendars"
    local hidden = self.settings:readSetting(key) or {}
    local data = self.settings:readSetting("schedule") or {}
    local items = {}
    for id, item in pairs((people and (data.people or {}) or data.calendars) or {}) do
        local source = people and id or item.key
        items[#items + 1] = { (hidden[source] and "–  " or "+  ") .. item.name, function(page)
            hidden[source] = not hidden[source] or nil
            self.settings:saveSetting(key, hidden)
            self.settings:flush()
            self:showDay(self.date)
            self:filters(people, page)
        end }
    end
    if #items == 0 then return notice("Обновите расписание для выбора фильтров.") end
    self:choose(people and "Люди (+ видны)" or "Календари (+ видны)", items, first)
end

function HomeHub:search()
    local dialog
    dialog = InputDialog:new {
        title = "Поиск в загруженных неделях",
        buttons = {{
            { text = "Отмена", callback = function() UIManager:close(dialog) end },
            { text = "Найти", is_enter_default = true, callback = function()
                local query = dialog:getInputText():match("^%s*(.-)%s*$")
                if query == "" then return end
                UIManager:close(dialog)
                local matches = Cache.search(Cache.days(self.settings), query)
                local entries = {}
                for _, item in ipairs(matches) do
                    local date = item.date
                    entries[#entries + 1] = { Data.shortDay(date) .. "  " .. item.title, function()
                        self.mode = "day"
                        self:showDay(date)
                    end }
                end
                if #entries == 0 then return notice("В загруженных неделях ничего не найдено.") end
                self:choose("Найдено: " .. #entries, entries)
            end },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function HomeHub:options()
    local large = self.settings:readSetting("large")
    local interval = self.settings:readSetting("interval") or 30
    local function save(key, value)
        self.settings:saveSetting(key, value)
        self.settings:flush()
        self:showDay(self.date)
    end
    local snapshot = self.settings:readSetting("schedule") or {}
    local available = snapshot.koreader_version or ""
    local token = self.settings:readSetting("widget_token")
    local entries = {
        { token and "Обновить" or "Подключить", function()
            if token then self:refresh(self.date, not snapshot.generated and self.date == self:today() and self.mode ~= "month")
            else self:connectCalendar() end
        end },
        { "Сегодня", function() self:navigate(self:today()) end },
        { "Повернуть", function() self:toggleRotation(self.date) end },
        { "К книге", function() self:leaveCalendar() end },
        { self.mode == "desk" and "Вернуться к дню" or "Настольный режим", function()
            self.mode = self.mode == "desk" and "day" or "desk"
            self:showDay(self:today())
        end },
        { "Дела и покупки", function() require("homehub_lists").open(self) end },
        { "Поиск по расписанию", function() self:search() end },
        { "Люди", function() self:filters(true) end },
        { "Календари", function() self:filters(false) end },
        { large and "Обычный шрифт" or "Крупный шрифт", function() save("large", not large) end },
        { "Загрузить 30 дней", function() self:refresh(self:today(), false, 42, false, true) end },
        { "Настольный режим · " .. interval .. " мин", function()
            self:choose("Обновлять при включённом Wi-Fi", {
                { "15 минут", function() save("interval", 15) end },
                { "30 минут", function() save("interval", 30) end },
                { "60 минут", function() save("interval", 60) end },
            })
        end },
        { "Версия " .. VERSION, function()
            notice("На Kindle: " .. VERSION .. "\nПо последней сводке: " .. (available ~= "" and available or "обновите календарь"))
        end },
    }
    local generated = snapshot.generated
    self:choose(generated and ("Сводка от " .. Data.dateLabel(generated) .. " в " .. generated:sub(12, 16))
        or "Домашний календарь", entries)
end

local function period(date, mode)
    if mode == "month" then
        return Data.weekStart(require("homehub_layout").monthStart(date)), 42
    end
    return Data.weekStart(date), 7
end

function HomeHub:navigate(date)
    local start, span = period(date, self.mode)
    local weeks = self.settings:readSetting("week_schedules") or {}
    self:showDay(date)
    if not self.settings:readSetting("widget_token") or not NetworkMgr:isConnected() then return end
    for offset = 0, span - 1, 7 do
        if not weeks[Data.offset(start, offset)] then
            self:refresh(date, false, span, true)
            break
        end
    end
end

function HomeHub:showDay(date, status, page_number, expanded)
    self:closeViewer()
    if self.book_rotation == nil then
        self.book_rotation = Screen:getRotationMode()
        self:setRotation(Screen.DEVICE_ROTATED_UPRIGHT)
    end
    self.mode = self.mode or "day"
    local today = self:today()
    date = date or today
    self.date = date
    local token = self.settings:readSetting("widget_token")
    local weeks = self.settings:readSetting("week_schedules") or {}
    local raw = token and (weeks[Data.weekStart(date)] or self.settings:readSetting("schedule"))
    local cached = Data.normalize(raw, self.settings:readSetting("hidden_calendars"), self.settings:readSetting("hidden_people"))
    local cache, index = Data.weekView(cached, date)
    local landscape = Screen:getWidth() > Screen:getHeight()
    local function turn(delta)
        if self.mode == "desk" then return true end
        local next_date = self.mode == "month" and require("homehub_layout").shiftMonth(date, delta)
            or Data.offset(date, delta * (self.mode == "week" and 7 or 1))
        self:navigate(next_date)
        return true
    end
    local function button(label, callback) return { text = label, callback = callback } end
    local function update()
        if token then self:refresh(date, not raw and date == today and self.mode ~= "month")
        else self:connectCalendar() end
    end
    local actions = {
        button(token and "Обновить" or "Подключить", update),
        button("Повернуть", function() self:toggleRotation(date) end),
        button("К книге", function() self:leaveCalendar() end),
    }
    local navigation = { button("‹", function() turn(-1) end), button("Сегодня", function() self:navigate(self:today()) end) }
    if landscape then for _, b in ipairs(actions) do navigation[#navigation + 1] = b end end
    navigation[#navigation + 1] = button("›", function() turn(1) end)
    local buttons = { navigation }
    if not landscape then buttons[2] = actions end
    if self.mode == "desk" then
        buttons = {{ button("Меню", function() self:options() end), actions[1], actions[3] }}
    end
    local viewer
    local function on_close()
        if self.viewer == viewer then self.viewer = nil; self:leaveCalendar() end
    end
    local ok, page = pcall(function()
        return require("homehub_page"):new {
            now = Data.clock((self.settings:readSetting("schedule") or {}).generated),
            page_number = page_number, expanded = expanded,
            change_page = function(n, open) self:showDay(date, status, n, open) end,
            details = function(event)
                local lines = { event.title }
                if event.tentative then lines[#lines + 1] = "Предварительно" end
                for _, value in ipairs({event.time, event.who, event.location, event.note}) do
                    if value ~= "" then lines[#lines + 1] = value end
                end
                UIManager:show(TextViewer:new { title = Data.dateLabel(date), text = table.concat(lines, "\n\n") })
            end,
            cache = cache, day_index = index, today = today, status = status, buttons = buttons,
            landscape = landscape, turn_day = turn, close_callback = on_close, mode = self.mode,
            month_days = self.mode == "month" and Cache.days(self.settings) or nil,
            font_scale = self.settings:readSetting("large") and 1.15 or 1,
            set_mode = function(mode) self.mode = mode; self:navigate(date) end,
            open_menu = function() self:options() end,
            select_day = function(chosen) self:showDay(chosen, status) end,
        }
    end)
    if ok then viewer = page end
    if not viewer then
        viewer = FallbackViewer:new {
            title = "Домашний календарь", text = Data.render(cache, index, status, today),
            buttons_table = buttons, close_callback = on_close,
        }
    end
    self.viewer = viewer
    UIManager:show(viewer)
    self:armDesk()
end

function HomeHub:refresh(date, use_server_today, requested, automatic, prefetch)
    if self.loading then return end
    local viewer = self.viewer
    local function run()
        if self.loading or self.viewer ~= viewer then return end
        local token = self.settings:readSetting("widget_token")
        if not token then self:connectCalendar(); return end
        local start, span = period(date, self.mode)
        if requested then span = requested end
        if prefetch then start = Data.weekStart(date) end
        self.loading = true
        local ok, payload, failure = pcall(function()
            local from = not use_server_today and start or nil
            return require("homehub_network").fetch(token, self.path .. "/isrg-roots.pem", from, span)
        end)
        self.loading = false
        if not ok or not payload then
            self:showDay(date, ok and failure or "Не удалось обновить расписание.")
            return
        end
        local decoded, response = pcall(json.decode, payload)
        if use_server_today and decoded and type(response) == "table" and type(response.generated) == "string" then
            date = Data.today(response.generated) or date
            start = Data.weekStart(date)
        end
        local incoming = decoded and Cache.parse(response, start, span)
        if not incoming then
            self:showDay(date, "Сервер не вернул все дни. Попробуйте обновить неделю.")
            return
        end
        local weeks = Cache.merge(self.settings:readSetting("week_schedules") or {}, incoming, start)
        self.settings:saveSetting("week_schedules", weeks)
        self.settings:saveSetting("schedule", weeks[Data.weekStart(date)])
        self.settings:flush()
        self:showDay(date, prefetch and "Загружено 30 дней и соседние даты." or nil)
    end
    if automatic then run() else NetworkMgr:runWhenConnected(run) end
end

return HomeHub
