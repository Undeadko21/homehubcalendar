local Data = require("homehub_data")
local Cache = {}

-- Проверяем весь ответ до записи. Снимки хранятся полными неделями без фильтров.
function Cache.parse(raw, start, span)
    if type(raw) ~= "table" or type(raw.days) ~= "table" or #raw.days ~= span then return end
    local result = {}
    for i = 1, span, 7 do
        local first = Data.offset(start, i - 1)
        local chunk = {}
        for j = 0, 6 do chunk[j + 1] = raw.days[i + j] end
        local week = Data.normalize {
            generated = raw.generated, people = raw.people, days = chunk,
            calendars = raw.calendars, koreader_version = raw.koreader_version,
        }
        if not week or week.days[1].date ~= first then return end
        result[first] = week
    end
    return result
end

function Cache.merge(weeks, incoming, focus)
    local keys = {}
    for first, week in pairs(incoming) do weeks[first] = week end
    for first in pairs(weeks) do keys[#keys + 1] = first end
    table.sort(keys, function(a, b)
        if (incoming[a] == nil) ~= (incoming[b] == nil) then return incoming[a] ~= nil end
        if weeks[a].generated ~= weeks[b].generated then return weeks[a].generated > weeks[b].generated end
        return math.abs(os.difftime(Cache.time(a), Cache.time(focus))) < math.abs(os.difftime(Cache.time(b), Cache.time(focus)))
    end)
    for i = 13, #keys do weeks[keys[i]] = nil end
    return weeks
end

function Cache.time(date)
    return os.time { year = tonumber(date:sub(1,4)), month = tonumber(date:sub(6,7)), day = tonumber(date:sub(9,10)), hour = 12 }
end

function Cache.days(settings)
    local days, weeks = {}, settings:readSetting("week_schedules") or {}
    local hidden, people = settings:readSetting("hidden_calendars"), settings:readSetting("hidden_people")
    local function collect(raw)
        local week = Data.normalize(raw, hidden, people)
        for _, day in ipairs(week and week.days or {}) do days[day.date] = day end
    end
    collect(settings:readSetting("schedule"))
    for _, week in pairs(weeks) do collect(week) end
    return days
end

local function lower(s)
    return s:gsub("[A-Z]", string.lower):gsub("Ё", "ё"):gsub("\208[\144-\175]", function(c)
        local b = c:byte(2) + 32
        if b >= 192 then return string.char(209, b - 64) end
        return string.char(208, b)
    end)
end

function Cache.search(days, query)
    local dates, results = {}, {}
    query = lower(query)
    for date in pairs(days) do dates[#dates + 1] = date end
    table.sort(dates)
    for _, date in ipairs(dates) do
        for _, event in ipairs(days[date].events) do
            local fields = table.concat({event.title, event.who, event.location, event.note}, " ")
            if lower(fields):find(query, 1, true) then
                results[#results + 1] = { date = date, title = Data.eventLabel(event), time = event.time }
            end
        end
    end
    return results
end
return Cache
