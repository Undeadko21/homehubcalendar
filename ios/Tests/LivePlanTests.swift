import Foundation

@main
struct LivePlanTests {
    static func main() throws {
        let input = """
        {"people":[{"id":"a","name":"Анна"}],"events":[
          {"id":"e","title":"Урок","people":["kid"],"location":"Дом 5",
           "escort":{"mode":"escort","travel":{"minutes":20,"buffer":10},
           "pickup":{"person":"a","window":["2026-12-24T12:00:00+05:00","2026-12-24T12:20:00+05:00"]}},"calendars":["kids"],
           "start":"2026-12-24T11:00:00+05:00","end":"2026-12-24T12:00:00+05:00"},
          {"id":"m","title":"Встреча","people":["a"],"calendars":["work","home"],
           "start":"2026-12-24T11:25:00+05:00","end":"2026-12-24T11:50:00+05:00"},
          {"id":"t","title":"Возможно","tentative":true,"people":["a"],
           "start":"2026-12-24T13:00:00+05:00","end":"2026-12-24T14:00:00+05:00"},
          {"id":"x","title":"Нет","people":["a"],"absent":{"note":"не иду"},
           "start":"2026-12-24T11:00:00+05:00","end":"2026-12-24T12:00:00+05:00"},
          {"id":"q","title":"Тихо","people":["a","b"],"tentative_muted_people":["a"],
           "start":"2026-12-24T11:00:00+05:00","end":"2026-12-24T12:00:00+05:00"},
          {"id":"d","title":"Выходной","all_day":true,"start":"2026-12-24","end":"2026-12-25"}],
         "reminders":[
          {"kind":"duty","title":"Забрать","people":["a"],"id":"duty:e:pickup:2026-12-24T12:00:00+05:00","start":"2026-12-24T12:00:00+05:00"}]}
        """
        let snap = try Snapshot.decode(Data(input.utf8))
        let now = DateParse.parse("2026-12-24T05:30:00Z")!
        var opt = LiveOptions()
        opt.people = ["a"]
        let rows = LivePlan.entries(snap, hidden: ["work"], options: opt, now: now)
        precondition(rows.count == 2 && rows.allSatisfy { $0.conflict })
        precondition(rows[1].trip && rows[1].begin == DateParse.parse("2026-12-24T06:30:00Z"))
        precondition(rows[1].maps?.host == "maps.apple.com" && rows[1].names == "Анна")
        precondition(rows[1].end == DateParse.parse("2026-12-24T07:20:00Z"))
        let free = input.replacingOccurrences(of: "\"id\":\"m\"", with: "\"id\":\"m\",\"tentative_free_people\":[\"a\"]")
        let cleared = try Snapshot.decode(Data(free.utf8))
        precondition(!LivePlan.entries(cleared, hidden: [], options: opt, now: now).contains { $0.conflict })
        opt.excluded = ["kids"]
        precondition(LivePlan.entries(snap, hidden: ["work","home"], options: opt, now: now).isEmpty)
        opt.tentative = true
        let upcoming = LivePlan.entries(snap, hidden: [], options: opt, now: rows[0].end)
        precondition(upcoming.count == 1 && upcoming.first?.eventID == "t")
    }
}
