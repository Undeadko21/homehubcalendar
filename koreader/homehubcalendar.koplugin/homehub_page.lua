local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local GestureRange = require("ui/gesturerange")
local ButtonTable = require("ui/widget/buttontable")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local ScrollableContainer = require("ui/widget/container/scrollablecontainer")
local TextWidget = require("ui/widget/textwidget")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Data = require("homehub_data")
local Layout = require("homehub_layout")

local Screen = Device.screen
local BLACK = Blitbuffer.COLOR_BLACK
local WHITE = Blitbuffer.COLOR_WHITE
local DayPage = InputContainer:extend { covers_fullscreen = true }
local AgendaScroll = ScrollableContainer:extend {}

local function scale(size)
    return Screen:scaleBySize(size)
end

local function space(size)
    return VerticalSpan:new { width = scale(size) }
end

local function rule(width, thickness)
    return LineWidget:new { dimen = Geom:new { w = width, h = math.max(1, math.floor(scale(thickness))) } }
end

local function text(value, width, size, bold)
    return TextBoxWidget:new {
        text = value,
        width = width,
        face = Font:getFace(bold and "NotoSerif-Bold.ttf" or "NotoSerif-Regular.ttf", size),
        line_height = 0.18,
        fgcolor = BLACK,
        bgcolor = WHITE,
    }
end

local function eventRow(event, width, clock_width, compact, factor)
    local function size(base) return math.floor(base * factor + 0.5) end
    local gap = scale(12)
    local description_width = width - clock_width - gap
    local description = VerticalGroup:new { align = "left", allow_mirroring = false }
    description[1] = text(event.title, description_width, size(compact and 21 or 23), true)
    for _, detail in ipairs({ event.who, event.location }) do
        if detail ~= "" then
            description[#description + 1] = text(detail, description_width, size(17))
        end
    end
    if event.note ~= "" then
        description[#description + 1] = space(5)
        if Data.isTripNote(event.note) then
            local padding, border = scale(6), scale(1)
            local note = event.note:gsub("%s+(Забрать:)", "\n%1")
            description[#description + 1] = FrameContainer:new {
                padding = padding,
                bordersize = border,
                text(note, description_width - 2 * (padding + border), size(17), true),
            }
        else
            description[#description + 1] = text(event.note, description_width, size(17))
        end
    end
    local clock = event.time:gsub("^(%d%d:%d%d)–(%d%d:%d%d)$", "%1\n– %2")
    return HorizontalGroup:new {
        align = "top",
        allow_mirroring = false,
        text(clock, clock_width, size(18), true),
        HorizontalSpan:new { width = gap },
        description,
    }
end

function AgendaScroll:onScrollableSwipe(_, gesture)
    if gesture.pos:intersectWith(self.dimen) then
        if gesture.direction == "west" then return self.turn_day(1) end
        if gesture.direction == "east" then return self.turn_day(-1) end
    end
    return ScrollableContainer.onScrollableSwipe(self, nil, gesture)
end

local function headline(value, width, size)
    return TextWidget:new {
        text = value, max_width = width, face = Font:getFace("NotoSerif-Bold.ttf", size), bold = true,
    }
end

local function cell(label, w, h, font, selected, day, today)
    local edge = selected and scale(2) or 0
    local max_w = w - edge * 2 - 2
    local group = VerticalGroup:new { align = "center", allow_mirroring = false }
    if label then
        local unknown = day and day.unavailable
        -- Нет данных и пустой день различаются даже без цвета.
        group[1] = headline(label .. (unknown and "?" or ""), max_w, font)
        if day and not unknown and #day.events > 0 then
            local bar = math.floor((max_w - 2) * math.min(4, #day.events) / 5)
            group[2] = rule(math.max(1, bar), 2)
        end
    else
        group[1] = space(1)
    end
    return FrameContainer:new {
        padding = 0, bordersize = edge, radius = 0,
        background = today and Blitbuffer.COLOR_GRAY_E or WHITE,
        CenterContainer:new {
            dimen = Geom:new { w = w - 2 * edge, h = h - 2 * edge },
            group,
        },
    }
end

-- В альбомной ориентации сетка слева, в книжной над расписанием.
function DayPage:calendar(width, height, x, y, selected)
    local month = self.mode == "month"
    local column = not month and self.landscape
    local cols = column and 1 or 7
    local dates, rows = {}, column and 7 or 1
    local days = {}
    if month then
        dates, rows = Layout.monthGrid(selected)
        for date, day in pairs(self.month_days or {}) do days[date] = day end
    end
    for i, day in ipairs(self.cache.days) do
        if not month then dates[i] = day.date end
        if not days[day.date] then days[day.date] = day end
    end
    local grid = VerticalGroup:new { align = "left", allow_mirroring = false }
    local w = math.floor(width / cols)
    local legend_h = column and 0 or math.min(scale(23), math.floor(height / (rows + 1)))
    local h = math.floor((height - legend_h) / rows)
    local font = math.min(column and 19 or 18, math.max(10, math.floor((h - scale(7)) * 10 / scale(14))))
    local function row()
        return HorizontalGroup:new { align = "center", allow_mirroring = false }
    end
    if not column then
        local labels = row()
        for i, label in ipairs({"ПН","ВТ","СР","ЧТ","ПТ","СБ","ВС"}) do
            labels[i] = cell(label, w, legend_h, math.min(14, font))
        end
        grid[1] = labels
    end
    for i = 1, rows do
        local line = row()
        for j = 1, cols do
            local date = dates[(i - 1) * cols + j]
            local day = date and (days[date] or { unavailable = true })
            local label = date and (column and Data.shortDay(date) or tostring(tonumber(date:sub(9))))
            line[j] = cell(label, w, h - 1, font, date == selected, day, date == self.today)
        end
        grid[#grid + 1] = line
        grid[#grid + 1] = LineWidget:new { dimen = Geom:new { w = width, h = 1 } }
    end
    self.grid = { x = x, y = y + legend_h, w = w, h = h, rows = rows, cols = cols, dates = dates }
    self.ges_events.GridSwipe = {
        GestureRange:new {
            ges = "swipe", range = Geom:new { x = x, y = y, w = width, h = height },
        },
    }
    self.ges_events.SelectDay = {
        GestureRange:new {
            ges = "tap", range = Geom:new { x = x, y = y + legend_h, w = cols * w, h = rows * h },
        },
    }
    return grid
end

function DayPage:onGridSwipe(_, gesture)
    if gesture.direction == "west" then return self.turn_day(1) end
    if gesture.direction == "east" then return self.turn_day(-1) end
end

function DayPage:onSelectDay(_, gesture)
    local date = Layout.hit(self.grid, gesture.pos.x, gesture.pos.y)
    if date then self.select_day(date) end
    return true
end

function DayPage:footer(width)
    local buttons = {}
    if self.set_mode and self.mode ~= "desk" then
        local function tab(label, mode)
            return { text = self.mode == mode and "· " .. label .. " ·" or label,
                callback = function() self.set_mode(mode) end }
        end
        buttons[1] = { tab("День", "day"), tab("Неделя", "week"), tab("Месяц", "month"),
            { text = "Меню", callback = self.open_menu } }
    end
    for _, line in ipairs(self.buttons) do buttons[#buttons + 1] = line end
    return ButtonTable:new { width = width, buttons = buttons, show_parent = self, font_size = 16 }
end

function DayPage:init()
    self.mode = self.mode or (self.landscape and "week" or "day")
    local month, desk = self.mode == "month", self.mode == "desk"
    local calendar = month or self.mode == "week"
    local side = calendar and self.landscape
    local factor = (desk and 1.28 or 1) * (self.font_scale or 1)
    local screen_width, screen_height = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new { w = screen_width, h = screen_height }
    self.key_events.Close = { { "Back" } }
    local margin = scale(self.landscape and 12 or 18)
    local width = screen_width - 2 * margin
    local day = self.cache.days[self.day_index]
    local number, month_year, weekday = Data.dayHeading(day.date)
    local month_name = month_year:gsub(" %d%d%d%d$", "")
    local relative = Data.relativeDay(self.cache, self.day_index, self.today)
    local daily_title = weekday .. ", " .. number .. " " .. month_name
    local header = VerticalGroup:new {
        align = "left", allow_mirroring = false,
        headline(month and Layout.monthHeading(day.date) or
            (calendar and Data.weekHeading(self.cache.days[1].date) or daily_title), width, desk and 36 or 28),
        space(6),
        rule(width, 2),
    }
    local footer = self:footer(width)
    local viewport = math.max(1, screen_height - 2 * margin - header:getSize().h - footer:getSize().h - scale(10))
    local left = side and (month and math.floor(width * 0.49) or math.min(scale(100), math.floor(width / 4))) or 0
    local gap = side and scale(12) or 0
    local grid
    if calendar then
        local height = side and viewport or (month and math.floor(viewport * 0.55) or scale(66))
        grid = self:calendar(side and left or width, height, margin, margin + header:getSize().h, day.date)
        if not side then
            header = VerticalGroup:new { align = "left", allow_mirroring = false, header, grid }
            viewport = math.max(1, viewport - grid:getSize().h)
        end
    end
    local agenda_width = width - left - gap * 2
    local content_width = agenda_width - ScrollableContainer:getScrollbarWidth()
    local agenda = VerticalGroup:new { align = "left", allow_mirroring = false }
    agenda[#agenda + 1] = space(7)
    if calendar then
        agenda[#agenda + 1] = headline(daily_title, content_width, side and month and 20 or 23)
    elseif relative then
        agenda[#agenda + 1] = text(relative, content_width, 18, true)
    end
    local generated = self.cache.generated
    if generated then
        agenda[#agenda + 1] = text("Сводка от " .. Data.dateLabel(generated) .. " в " .. generated:sub(12, 16), content_width, 14)
    end
    if self.status then
        agenda[#agenda + 1] = text(self.status, content_width, 16)
    end
    agenda[#agenda + 1] = space(7)
    if day.unavailable then
        local hint = desk and "Расписание не загружено." or "Расписание не загружено. Нажмите «Обновить»."
        agenda[#agenda + 1] = text(hint, content_width, 21)
    elseif #day.events == 0 then
        agenda[#agenda + 1] = text("На этот день событий нет.", content_width, 21)
    end
    local clock_width = math.min(math.floor(content_width * 0.34), scale(math.floor(80 * factor)))
    for _, event in ipairs(day.events) do
        agenda[#agenda + 1] = space(7)
        agenda[#agenda + 1] = eventRow(event, content_width, clock_width, side, factor)
        agenda[#agenda + 1] = space(8)
        agenda[#agenda + 1] = rule(content_width, 1)
    end
    local scroll = AgendaScroll:new {
        dimen = Geom:new { w = agenda_width, h = viewport },
        show_parent = self, turn_day = self.turn_day, agenda,
    }
    self.cropping_widget = scroll
    local body = scroll
    if side then
        body = HorizontalGroup:new {
            align = "top", allow_mirroring = false,
            grid,
            HorizontalSpan:new { width = gap - 1 },
            LineWidget:new { dimen = Geom:new { w = 1, h = viewport } },
            HorizontalSpan:new { width = gap },
            scroll,
        }
    end
    self[1] = FrameContainer:new {
        padding = margin, bordersize = 0, width = screen_width, height = screen_height, background = WHITE,
        VerticalGroup:new { header, body, space(10), footer },
    }
end

function DayPage:onShow()
    UIManager:setDirty(self, "ui")
    return true
end

function DayPage:onClose()
    UIManager:close(self)
    return true
end

function DayPage:onCloseWidget()
    UIManager:setDirty(nil, "ui")
    if self.close_callback then self.close_callback() end
end

return DayPage
