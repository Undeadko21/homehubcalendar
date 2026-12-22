package.path = "koreader/homehubcalendar.koplugin/?.lua;" .. package.path
local Data = require("homehub_data")
assert(Data.clock("2026-01-01T00:00:00+05:30", 0) == "05:30")
assert(Data.clock("2026-01-01T00:00:00-03:00", 0) == "21:00")
local date = "2026-12-22"
local day = { date = date, events = {
    {time = "весь день"}, {time = "10:00–13:12"}, {time = "12:30–13:30"},
    {time = "13:12–14:00"}, {time = "15:00–16:00"},
    {time = "23:00–01:00", start = "2026-12-21T23:00:00+03:00", ["end"] = "2026-12-22T01:00:00+03:00"},
} }
local rows, past, active = Data.agenda(day, date, "13:12")
assert(#rows == 4 and past == 2 and active == 2)
assert(rows[1].current and rows[2].current and not rows[3].current)
assert(#Data.agenda(day, date, "13:12", true) == 6)
assert(#Data.agenda(day, "2026-12-23", "13:12") == 6)
assert(Data.agenda(day, date, "00:22")[1].event == day.events[6])
print("OK: границы встреч, ночь и часовой пояс")
