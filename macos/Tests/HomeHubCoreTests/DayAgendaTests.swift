import Foundation
import XCTest
@testable import HomeHubCore

final class DayAgendaTests: XCTestCase {
    func testIntervals() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        let first = try XCTUnwrap(DateParse.parse("2026-03-28", timeZone: calendar.timeZone))
        let second = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: first))
        let third = try XCTUnwrap(calendar.date(byAdding: .day, value: 2, to: first))
        let events = [
            Event(id: "night", title: "", start: "2026-03-28T23:00:00+01:00", end: "2026-03-29T04:00:00+02:00", people: ["a"]),
            Event(id: "day", title: "", start: "2026-03-29", end: "2026-03-30", allDay: true, people: ["a"]),
            Event(id: "hidden", title: "", start: "2026-03-28", end: "2026-03-31", people: ["b"]),
        ]
        let byDay = Agenda.byDay(events, in: DateInterval(start: first, duration: 86400 * 4), people: ["a"], calendar: calendar)
        XCTAssertEqual(byDay[first]?.map(\.id), ["night"])
        XCTAssertEqual(byDay[second]?.map(\.id), ["day","night"])
        XCTAssertNil(byDay[third])
    }

    func testCoverage() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        let snap = Snapshot(generated: "2026-12-29T12:05:00Z")
        XCTAssertTrue(snap.covers(try XCTUnwrap(DateParse.parse("2027-01-05T12:00:00Z")), calendar: cal))
        XCTAssertFalse(snap.covers(try XCTUnwrap(DateParse.parse("2027-01-06T00:00:00Z")), calendar: cal))
        XCTAssertFalse(Snapshot().covers(Date(), calendar: cal))
    }

    func testRangeAcrossClockChange() throws {
        let json = #"{"range_start":"2026-10-22T00:00:00+02:00","range_end":"2026-10-30T00:00:00+01:00"}"#
        let snap = try Snapshot.decode(Data(json.utf8))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        XCTAssertTrue(snap.covers(try XCTUnwrap(DateParse.parse("2026-10-29T12:00:00Z")), calendar: cal))
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        XCTAssertFalse(snap.covers(try XCTUnwrap(DateParse.parse("2026-10-22T01:00:00Z")), calendar: cal))
    }

    func testMeeting() throws {
        let bytes = Data(#"{"id":"x","title":"X","start":"2026-03-01","description":"Встреча https://us02web.zoom.us/j/234?pwd=abc"}"#.utf8)
        let event = try JSONDecoder().decode(MenuEvent.self, from: bytes)
        XCTAssertEqual(event.meeting?.absoluteString, "https://us02web.zoom.us/j/234?pwd=abc")
        for bad in ["http://meet.google.com/a", "https://zoom.us.example.org/j/1", "https://example.com@zoom.us/j/1", "file:///tmp/file"] {
            XCTAssertNil(MenuEvent.meetingURL(in: bad))
        }
    }
}
