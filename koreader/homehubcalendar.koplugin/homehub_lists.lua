-- Списки используют собственный ключ, отдельно от доступа к календарю.
local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local NetworkMgr = require("ui/network/manager")
local Screen = require("device").screen
local UIManager = require("ui/uimanager")
local json = require("json")

local Lists = {}
local KEY, PENDING = "lists_token", "lists_pending"
local FILE = "/homehubcalendar-lists.txt"

local function notice(text)
    UIManager:show(InfoMessage:new { text = text })
end

local function trim(text)
    return (text or ""):match("^%s*(.-)%s*$")
end

local function valid(token)
    return type(token) == "string" and #token == 36 and token:match("^kl1%.[%w_%-]+$")
end

local function clean(text)
    return (text:gsub("%s+", " "))
end

local function parse(payload)
    local ok, response = pcall(json.decode, payload)
    if not ok or type(response) ~= "table" or type(response.lists) ~= "table" then return end
    for _, list in ipairs(response.lists) do
        if type(list) ~= "table" or type(list.id) ~= "number" or type(list.name) ~= "string"
            or type(list.items) ~= "table" then return end
        for _, item in ipairs(list.items) do
            if type(item) ~= "table" or type(item.id) ~= "number" or type(item.text) ~= "string"
                or type(item.done) ~= "boolean" then return end
        end
    end
    return response.lists
end

function Lists.clear(hub)
    hub.settings:delSetting(KEY)
    hub.settings:delSetting(PENDING)
end

local function flush(hub)
    local function requestId(settings)
        local pending = settings:readSetting(PENDING)
        return pending and pending.action and pending.action.request_id
    end
    local expected = hub.settings:readSetting(KEY)
    local id = requestId(hub.settings)
    local ok, saved = pcall(function()
        local result = hub.settings:flush()
        local disk = require("luasettings"):open(hub.settings.file)
        if result == false or disk:readSetting(KEY) ~= expected or requestId(disk) ~= id then
            hub.settings = disk
            return false
        end
        return true
    end)
    if not ok or not saved then
        notice("Не удалось сохранить данные. Проверьте свободное место на Kindle.")
        return false
    end
    os.remove(hub.settings.file .. ".old")
    return true
end

local function menu(title, rows)
    local dialog
    for _, row in ipairs(rows) do
        for _, button in ipairs(row) do
            local action = button.callback
            button.callback = function()
                UIManager:close(dialog)
                if action then action() end
            end
        end
    end
    dialog = ButtonDialog:new { title = title, buttons = rows, width = math.floor(Screen:getWidth() * 0.94) }
    UIManager:show(dialog)
end

local function input(title, password, callback)
    local dialog
    dialog = InputDialog:new {
        title = title,
        text_type = password and "password" or nil,
        buttons = {{
            { text = "Отмена", callback = function() UIManager:close(dialog) end },
            { text = password and "Подключить" or "Добавить", is_enter_default = true, callback = function()
                local value = trim(dialog:getInputText())
                if password and not valid(value) then return notice("Нужен отдельный код списков kl1.") end
                if not password and (value == "" or select(2, value:gsub("[^\128-\191]", "")) > 500) then
                    return notice("Введите от 1 до 500 символов.")
                end
                UIManager:close(dialog)
                callback(value)
            end },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

local display, request

local function retry(hub, token, action, list_id, page, message)
    menu(message .. " Проверьте результат или повторите ту же команду.", {
        {{ text = "Повторить", callback = function() request(hub, token, action, list_id, page) end }},
        {{ text = "Открыть без повтора", callback = function()
            if token ~= hub.settings:readSetting(KEY) then return end
            hub.settings:delSetting(PENDING)
            if not flush(hub) then return end
            request(hub, token, nil, list_id, page)
        end }},
        {{ text = "Закрыть" }},
    })
end

request = function(hub, token, action, list_id, page, connect)
    local previous = hub.settings:readSetting(KEY)
    NetworkMgr:runWhenConnected(function()
        if previous ~= hub.settings:readSetting(KEY) or (not connect and token ~= previous) then return end
        if action then
            local pending = hub.settings:readSetting(PENDING)
            if not pending or pending.action.request_id ~= action.request_id then return end
        end
        local ok, payload, failure, code = pcall(function()
            return require("homehub_network").lists(token, hub.path .. "/isrg-roots.pem", action)
        end)
        local lists = ok and payload and parse(payload)
        if not lists then
            local message = ok and failure or "Не удалось получить списки."
            if not connect and (code == 401 or code == 403) then
                Lists.clear(hub)
                if not flush(hub) then return end
            elseif action and code ~= 404 and code ~= 409 and code ~= 422 then
                return retry(hub, token, action, list_id, page, message)
            elseif action then
                hub.settings:delSetting(PENDING)
                if not flush(hub) then return end
            end
            return notice(message)
        end
        if connect then
            if token ~= previous then Lists.clear(hub) end
            hub.settings:saveSetting(KEY, token)
            if not flush(hub) then return end
        end
        if connect == FILE and not os.remove(hub.path .. FILE) then
            notice("Подключено. Удалите файл кода из папки плагина.")
        end
        if action then
            hub.settings:delSetting(PENDING)
            if not flush(hub) then return end
        end
        display(hub, token, lists, list_id, page)
    end)
end

local function submit(hub, token, action, list_id, page)
    if token ~= hub.settings:readSetting(KEY) then return end
    if hub.settings:readSetting(PENDING) then return Lists.open(hub) end
    -- Сохраняем идентификатор до отправки, в том числе на случай потери сети после записи.
    local file = io.open("/dev/urandom", "rb")
    local bytes = file and file:read(16)
    if file then file:close() end
    if not bytes or #bytes ~= 16 then return notice("Не удалось подготовить запись.") end
    action.request_id = bytes:gsub(".", function(b) return string.format("%02x", b:byte()) end)
    hub.settings:saveSetting(PENDING, { action = action, list_id = list_id, page = page })
    if not flush(hub) then return end
    request(hub, token, action, list_id, page)
end

display = function(hub, token, lists, list_id, page)
    local current
    for _, list in ipairs(lists) do
        if list.id == list_id then current = list end
    end
    local items = current and current.items or lists
    local rows = {}
    local function row(text, callback)
        rows[#rows + 1] = {{ text = text, callback = callback }}
    end
    local size = Screen:getWidth() > Screen:getHeight() and 4 or 7
    local pages = math.max(1, math.ceil(#items / size))
    page = math.min(page or 1, pages)
    local function show(p) display(hub, token, lists, list_id, p) end
    if current then
        row("+ Добавить", function()
            input("Новый пункт", false, function(text)
                submit(hub, token, { list_id = current.id, text = text }, current.id, page)
            end)
        end)
    elseif #items == 0 then
        row("Создайте первый список в календаре")
    end
    for i = (page - 1) * size + 1, math.min(page * size, #items) do
        local item = items[i]
        if current then
            row((item.done and "☑  " or "☐  ") .. clean(item.text), function()
                submit(hub, token, { item_id = item.id, done = not item.done }, current.id, page)
            end)
        else
            local count = 0
            for _, entry in ipairs(item.items) do if not entry.done then count = count + 1 end end
            row(clean(item.name) .. "  ·  " .. count, function() display(hub, token, lists, item.id) end)
        end
    end
    if pages > 1 then
        rows[#rows + 1] = {
            { text = "‹", enabled = page > 1, callback = function() show(page - 1) end },
            { text = page .. " / " .. pages, enabled = false },
            { text = "›", enabled = page < pages, callback = function() show(page + 1) end },
        }
    end
    rows[#rows + 1] = {
        { text = "Обновить", callback = function() request(hub, token, nil, list_id, page) end },
        { text = current and "Все списки" or "Закрыть",
          callback = current and function() display(hub, token, lists) end or nil },
    }
    menu(current and clean(current.name) or "Дела и покупки", rows)
end

function Lists.connect(hub)
    input("Код списков kl1.", true, function(token) request(hub, token, nil, nil, nil, true) end)
end

function Lists.import(hub)
    local file = io.open(hub.path .. FILE, "rb")
    if not file then return notice("Положите homehubcalendar-lists.txt в папку плагина.") end
    local token = trim(file:read(128))
    file:close()
    if not valid(token) then return notice("В файле нужен отдельный код списков kl1.") end
    request(hub, token, nil, nil, nil, FILE)
end

function Lists.disconnect(hub)
    Lists.clear(hub)
    if not flush(hub) then return end
    notice("Код списков удалён с Kindle.")
end

function Lists.open(hub)
    local token = hub.settings:readSetting(KEY)
    if not valid(token) then
        return menu("Списки требуют отдельного доступа", {
            {{ text = "Ввести код списков", callback = function() Lists.connect(hub) end }},
            {{ text = "Импортировать с USB", callback = function() Lists.import(hub) end }},
            {{ text = "Закрыть" }},
        })
    end
    local pending = hub.settings:readSetting(PENDING)
    if pending then return retry(hub, token, pending.action, pending.list_id, pending.page, "Нет подтверждения.") end
    request(hub, token)
end

return Lists
