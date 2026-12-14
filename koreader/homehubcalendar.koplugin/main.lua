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
            { text = "Подключить календарь", callback = function() self:connectCalendar() end },
            { text = "Импортировать код с USB", callback = function() self:importConnection() end },
        },
    }
end

local function notice(text)
    UIManager:show(InfoMessage:new { text = text })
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

function HomeHub:closeViewer()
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
    if rotation then self:setRotation(rotation) end
end

function HomeHub:toggleRotation(date, status)
    local landscape = Screen:getWidth() > Screen:getHeight()
    self:closeViewer()
    self.rotated_week = not landscape
    self:setRotation(landscape and Screen.DEVICE_ROTATED_UPRIGHT or Screen.DEVICE_ROTATED_CLOCKWISE)
    self:showDay(date, status)
end

function HomeHub:today()
    local cache = self.settings:readSetting("schedule")
    return cache and cache.generated and Data.today(cache.generated) or os.date("%Y-%m-%d")
end

function HomeHub:showDay(date, status)
    self:closeViewer()
    if self.book_rotation == nil then
        self.book_rotation = Screen:getRotationMode()
        self:setRotation(Screen.DEVICE_ROTATED_UPRIGHT)
        self.calendar_view = self.settings:readSetting("calendar_view")
        if self.calendar_view ~= "day" and self.calendar_view ~= "week" then
            self.calendar_view = "month"
        end
        self.today_tab = false
        self.rotated_week = false
        self.calendar_date = nil
    end
    local token = self.settings:readSetting("widget_token")
    local today = self:today()
    date = self.today_tab and today or date or today
    local latest = token and self.settings:readSetting("schedule")
    local current_day_unknown = not latest and date == today
    local start = Data.weekStart(date)
    local weeks = token and self.settings:readSetting("week_schedules") or {}
    local cached = Data.normalize(weeks[start] or latest)
    local cache, index = Data.weekView(cached, date)
    local landscape = Screen:getWidth() > Screen:getHeight()
    local view = self.today_tab and "today" or (landscape and self.rotated_week and "week") or self.calendar_view
    local split = landscape and view == "week"
    local function selectDate(chosen)
        local chosen_start = Data.weekStart(chosen)
        local missing = Data.dayFromCaches(weeks, latest, chosen).unavailable
        self:showDay(chosen, chosen_start == start and status or nil)
        if token and missing and chosen_start ~= start and NetworkMgr:isConnected() then
            local selected_viewer = self.viewer
            UIManager:nextTick(function()
                if self.viewer == selected_viewer then self:refresh(chosen) end
            end)
        end
        return true
    end
    local function turn(delta)
        if view == "today" then return false end
        local next_date = view == "month" and Data.shiftMonth(date, delta)
            or Data.offset(date, delta * (view == "week" and 7 or 1))
        return selectDate(next_date)
    end
    local function button(label, callback)
        return { text = label, callback = callback }
    end
    local controls = {}
    if view ~= "today" then
        controls[1] = {
            button("‹", function() turn(-1) end),
            button("›", function() turn(1) end),
        }
        local modes = {}
        for _, item in ipairs({ { "day", "День" }, { "week", "Неделя" }, { "month", "Месяц" } }) do
            local mode, label = item[1], item[2]
            local entry = button(label, function()
                self.calendar_view = mode
                self.rotated_week = false
                self.settings:saveSetting("calendar_view", mode)
                self.settings:flush()
                self:showDay(date, status)
            end)
            entry.font_bold = view == mode
            modes[#modes + 1] = entry
        end
        controls[#controls + 1] = modes
    end
    local calendar_controls = {
        button(token and "Обновить" or "Подключить", function()
            if token then self:refresh(date, current_day_unknown) else self:connectCalendar() end
        end),
        button("Повернуть", function() self:toggleRotation(date, status) end),
        button("К книге", function() self:leaveCalendar() end),
    }
    local tabs = {
        button("Сегодня", function()
            self.calendar_date = not self.today_tab and date or self.calendar_date
            self.today_tab = true
            self:showDay(today)
        end),
        button("Календарь", function()
            local chosen = self.today_tab and self.calendar_date or date
            self.today_tab = false
            self:showDay(chosen)
        end),
    }
    tabs[self.today_tab and 1 or 2].font_bold = true
    local buttons = { calendar_controls, tabs }
    local date_rows = {}
    if view == "month" then
        date_rows[1] = {}
        for _, label in ipairs({ "Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс" }) do
            date_rows[1][#date_rows[1] + 1] = { text = label, enabled = false, font_size = 14 }
        end
        for _, dates in ipairs(Data.monthRows(date)) do
            local row = {}
            for _, day in ipairs(dates) do
                local chosen = day
                local known = chosen and Data.dayFromCaches(weeks, latest, chosen)
                row[#row + 1] = {
                    text = chosen and tostring(tonumber(chosen:sub(9, 10)))
                        .. (known and #known.events > 0 and "·" or "") or " ",
                    font_bold = chosen == date, font_size = 16, enabled = not not chosen,
                    callback = chosen and function() selectDate(chosen) end or nil,
                }
            end
            date_rows[#date_rows + 1] = row
        end
    elseif view == "week" and not split then
        local weekdays, row = {}, {}
        for _, day in ipairs(cache.days) do
            local chosen = day.date
            weekdays[#weekdays + 1] = {
                text = Data.shortDay(chosen):match("^%S+"), enabled = false, font_size = 14,
            }
            row[#row + 1] = {
                text = chosen:sub(9, 10),
                font_bold = chosen == date, font_size = 17,
                callback = function() selectDate(chosen) end,
            }
        end
        date_rows[1], date_rows[2] = weekdays, row
    end
    local tomorrow = view == "today" and Data.dayFromCaches(weeks, latest, Data.offset(today, 1)) or nil
    local title = view == "today" and "Сегодня"
        or view == "month" and Data.monthHeading(date)
        or view == "week" and Data.weekHeading(start)
        or nil
    local viewer
    local function on_close()
        if self.viewer == viewer then
            self.viewer = nil
            self:leaveCalendar()
        end
    end
    local ok, page = pcall(function()
        return require("homehub_page"):new {
            cache = cache, day_index = index, today = today, status = status, buttons = buttons,
            landscape = landscape, split = split, turn_day = turn, close_callback = on_close,
            select_day = selectDate, title = title, controls = controls, date_rows = date_rows,
            tomorrow = tomorrow,
        }
    end)
    if ok then viewer = page end
    if not viewer then
        local fallback_buttons = {}
        for _, rows in ipairs({ controls, date_rows, buttons }) do
            for _, row in ipairs(rows) do fallback_buttons[#fallback_buttons + 1] = row end
        end
        viewer = FallbackViewer:new {
            title = title or "Домашний календарь",
            text = Data.render(cache, index, status, today),
            buttons_table = fallback_buttons,
            close_callback = on_close,
        }
    end
    self.viewer = viewer
    UIManager:show(viewer)
end

function HomeHub:refresh(date, use_server_today)
    if self.loading then return end
    local viewer = self.viewer
    NetworkMgr:runWhenConnected(function()
        if self.loading or (viewer and self.viewer ~= viewer) then return end
        local token = self.settings:readSetting("widget_token")
        if not token then return end
        local start = Data.weekStart(date)
        self.loading = true
        local ok, payload, failure = pcall(function()
            local from = not use_server_today and start or nil
            return require("homehub_network").fetch(token, self.path .. "/isrg-roots.pem", from)
        end)
        self.loading = false
        if not ok or not payload then
            self:showDay(date, ok and failure or "Не удалось обновить расписание.")
            return
        end
        local decoded, response = pcall(json.decode, payload)
        response = decoded and Data.normalize(response)
        if not response then
            self:showDay(date, "Сервер вернул расписание в неожиданном формате.")
            return
        end
        if use_server_today then
            date = Data.today(response.generated) or date
            start = Data.weekStart(date)
        end
        local weeks = self.settings:readSetting("week_schedules") or {}
        if response.days[1].date == start and #response.days == 7 then
            weeks[start] = response
            local next_start = Data.weekStart(Data.offset(date, 1))
            if self.today_tab and next_start ~= start and not weeks[next_start] then
                local loaded, next_week = pcall(function()
                    local result = require("homehub_network").fetch(token, self.path .. "/isrg-roots.pem", next_start)
                    return result and Data.normalize(json.decode(result))
                end)
                if loaded and next_week and #next_week.days == 7 and next_week.days[1].date == next_start then
                    weeks[next_start] = next_week
                end
            end
            local starts = {}
            for day in pairs(weeks) do starts[#starts + 1] = day end
            table.sort(starts, function(a, b)
                return weeks[a].generated > weeks[b].generated
            end)
            for i = 5, #starts do weeks[starts[i]] = nil end
            self.settings:saveSetting("week_schedules", weeks)
        elseif Data.weekStart(self:today()) ~= start then
            self:showDay(date, "Эта неделя ещё недоступна на сервере.")
            return
        end
        self.settings:saveSetting("schedule", response)
        self.settings:flush()
        self:showDay(date)
    end)
end

return HomeHub
