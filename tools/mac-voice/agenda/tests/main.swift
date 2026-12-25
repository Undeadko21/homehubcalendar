import Foundation
let data = Data(#"""
{"generated":"2026-12-25T09:00:00Z",
 "people":[{"id":"a","name":"Толя"},{"id":"b","name":"Оля"},{"id":"c","name":"Марк"}],
 "events":[
 {"id":"1","start":"2026-12-25T08:30:00Z","end":"2026-12-25T09:00:00Z","title":"Завтрак","people":["a"]},
 {"id":"2","start":"2026-12-25T09:00:00Z","end":"2026-12-25T10:00:00Z","title":"Проект","people":["a"]},
 {"id":"3","start":"2026-12-25T11:00:00Z","end":"2026-12-25T12:00:00Z","title":"Секрет","people":["a"],"calendars":["private"]},
 {"id":"4","start":"2026-12-26T14:00:00Z","end":"2026-12-26T15:00:00Z","title":"Теннис","people":["c"],"escort":{"pickup":{"person":"a"},"dropoff":{"person":"b"}}},
 {"id":"5","start":"2026-12-26T09:00:00Z","end":"2026-12-26T10:00:00Z","title":"Йога","people":["b"]},
 {"id":"6","start":"2026-12-25T12:00:00Z","end":"2026-12-25T13:00:00Z","title":"Обед","people":["a","b"],"tentative":true},
 {"id":"7","start":"2026-12-27","end":"2026-12-28","title":"День рождения Лены","people":["b"],"all_day":true},
 {"id":"8","start":"2026-12-27T23:00:00Z","end":"2026-12-28T00:00:00Z","title":"Кино","people":["a"]}
 ],
 "widget":{"birthdays":[{"text":"🎂 Скрытый — завтра","days":1},{"text":"⭐ Другое","days":1}]}}
"""#.utf8)
var cal = Calendar(identifier: .gregorian)
cal.timeZone = .gmt
let snap = try Snapshot.decode(data)
var s = Schedule(snapshot: snap, hidden: ["private"], calendar: cal, now: DateParse.parse(snap.generated)!)
s.birthdayFeed = try JSONDecoder().decode(BirthdayFeed.self, from: data)
func check(_ question: String, _ include: String, _ exclude: String = "Секрет") {
    let report = s.reply(question, profile: "a")
    let text = report.title + report.lines.joined()
    precondition(text.contains(include) && !text.contains(exclude), "\(question) — \(text)")
}
check("Что у меня сегодня?", "Завтрак")
check("Какая следующая встреча?", "Обед", "Проект")
check("Сейчас", "Проект", "Завтрак")
check("Что завтра у Оли?", "Йога", "Теннис")
check("Когда у Марка теннис?", "Теннис")
check("Какие планы на выходные?", "Кино", "Йога")
check("Что у всех завтра?", "Йога")
check("Общие", "Обед", "Проект")
check("Что 26 декабря у Марка?", "Теннис")
check("28 декабря", "ничего", "Кино")
check("Предварительные", "Предварительно", "Проект")
check("Кто забирает Марка?", "Забирает — Толя", "Отвозит")
check("Кто отвозит Марка?", "Отвозит — Оля", "Забирает")
check("Дни рождения", "Лены", "Скрытый")
check("31 февраля", "Проверьте")
check("12 января", "нет этой даты")
s = Schedule(snapshot: snap, hidden: [], calendar: cal, now: s.now, birthdayFeed: s.birthdayFeed)
check("Дни рождения", "Скрытый", "Другое")
print("OK")
