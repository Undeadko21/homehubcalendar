-- Календарная сетка и геометрия касаний без зависимостей от экрана KOReader.
local Data = require("homehub_data")
local Layout = {}

local months = { "Январь", "Февраль", "Март", "Апрель", "Май", "Июнь",
    "Июль", "Август", "Сентябрь", "Октябрь", "Ноябрь", "Декабрь" }

function Layout.monthStart(date)
    return date:sub(1, 7) .. "-01"
end

function Layout.monthHeading(date)
    return months[tonumber(date:sub(6, 7))] .. " " .. date:sub(1, 4)
end

function Layout.shiftMonth(date, delta)
    local year, month = tonumber(date:sub(1, 4)), tonumber(date:sub(6, 7))
    local serial = year * 12 + month - 1 + delta
    local next_first = string.format("%04d-%02d-01", math.floor((serial + 1) / 12), (serial + 1) % 12 + 1)
    local last = Data.offset(next_first, -1)
    return last:sub(1, 8) .. string.format("%02d", math.min(tonumber(date:sub(9)), tonumber(last:sub(9))))
end

function Layout.monthGrid(date)
    local first = Layout.monthStart(date)
    local monday = Data.weekStart(first)
    local dates = {}
    local rows = 0
    for i = 1, 42 do
        local d = Data.offset(monday, i - 1)
        if d:sub(1, 7) == first:sub(1, 7) then
            dates[i] = d
            rows = math.ceil(i / 7)
        end
    end
    return dates, rows
end

function Layout.hit(grid, x, y)
    local col = math.floor((x - grid.x) / grid.w)
    local row = math.floor((y - grid.y) / grid.h)
    if col < 0 or col >= grid.cols or row < 0 or row >= grid.rows then return end
    return grid.dates[row * grid.cols + col + 1]
end

return Layout
