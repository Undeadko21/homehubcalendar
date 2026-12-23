import Foundation
import XCTest
@testable import HomeHubCore

final class OutlookTests: XCTestCase {
    func testFlagsIndependentAndBackwardCompatible() throws {
        let data = Data(#"""
        {"events":[
          {"id":"a","title":"План","start":"2026-12-23T09:00:00Z","end":"2026-12-23T10:00:00Z","tentative":true,"tentative_free_people":["a"],"people":["a","b"]},
          {"id":"b","title":"Обзор","start":"2026-12-23T11:00:00Z","end":"2026-12-23T12:00:00Z","tentative_busy":false,"tentative_remind":false},
          {"id":"c","title":"Итог","start":"2026-12-23T14:00:00Z","end":"2026-12-23T15:00:00Z"},
          {"id":"d","title":"Весь день","start":"2026-12-23","end":"2026-12-24","all_day":true,"tentative_busy":false}
        ]}
        """#.utf8)
        let snap = try Snapshot.decode(data)
        let events = try Snapshot.decode(JSONEncoder().encode(snap)).events
        XCTAssertEqual(events.map(\.displayTitle), ["Предв. · План", "Обзор", "Итог", "Весь день"])
        XCTAssertEqual(events.map(\.title), ["План", "Обзор", "Итог", "Весь день"])
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = try XCTUnwrap(DateParse.parse("2026-12-23T08:00:00Z"))
        let day = try XCTUnwrap(cal.dateInterval(of: .day, for: now))
        let items = try XCTUnwrap(Agenda.byDay(events, in: day, people: [], calendar: cal)[day.start])
        XCTAssertEqual(items.count, 4)
        let gaps = WidgetSchedule.gaps(items, on: now, now: now, calendar: cal)
        XCTAssertEqual(gaps.map(\.duration), [3600, 14400, 25200])
        let personal = WidgetSchedule.gaps(items, on: now, now: now, people: ["a"], calendar: cal)
        XCTAssertEqual(personal.map(\.duration), [21600, 25200])
        let plans = EventReminder.plans(events: events, choices: ["event:a": 5, "event:b": 5, "event:c": 5], now: now)
        XCTAssertEqual(Set(plans.keys), ["event:a", "event:c"])
    }
}
