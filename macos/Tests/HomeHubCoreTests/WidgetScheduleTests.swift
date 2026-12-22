import XCTest
@testable import HomeHubCore

final class WidgetScheduleTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }

    func testMonthStartsMondayAndWeekCrossesYear() {
        let feb = WidgetSchedule.dates(now: date("2024-02-20"), month: true, calendar: calendar)
        XCTAssertEqual(feb.firstIndex(of: date("2024-02-01")), 3)
        XCTAssertEqual(feb.compactMap { $0 }.last, date("2024-02-29"))
        let week = WidgetSchedule.dates(now: date("2026-12-30"), month: false, calendar: calendar)
        XCTAssertEqual(week.count, 7)
        XCTAssertEqual(week.compactMap { $0 }.last, date("2027-01-05"))
    }

    private func date(_ string: String) -> Date { DateParse.parse(string, timeZone: calendar.timeZone)! }

    func testOverlapsGapsAndAllDay() {
        let now = date("2026-02-09T08:01:30")
        func at(_ hhmm: String) -> Date { date("2026-02-09T" + hhmm) }
        func item(_ a: String, _ b: String, allDay: Bool = false) -> AgendaItem {
            AgendaItem(event: Event(id: a, title: "", start: a, end: b, allDay: allDay), start: at(a), end: at(b))
        }
        let busy = [item("10:30","12:00"), item("09:00","11:00"), item("12:20","13:00"), item("19:30","23:00")]
        XCTAssertEqual(WidgetSchedule.gaps(busy, on: now, now: now, calendar: calendar), [
            DateInterval(start: at("08:02"), end: at("09:00")), DateInterval(start: at("13:00"), end: at("19:30"))
        ])
        XCTAssertTrue(WidgetSchedule.gaps([item("00:00","00:00", allDay: true)], on: now, now: now, calendar: calendar).isEmpty)
        XCTAssertTrue(WidgetSchedule.gaps([], on: now, now: at("22:01"), calendar: calendar).isEmpty)
    }
}
