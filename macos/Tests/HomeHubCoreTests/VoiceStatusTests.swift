import XCTest
@testable import HomeHubCore

final class VoiceStatusTests: XCTestCase {
    func testStatus() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let stamp = "2026-11-03T08:00:00Z"
        let now = try XCTUnwrap(DateParse.parse(stamp))
        let person = Person(id: "a", name: "Анна", color: nil, emoji: nil)
        func event(_ id: String, _ owner: String, _ calendars: [String]) -> Event {
            Event(id: id, title: "Секрет", start: stamp, end: "2026-11-03T09:00:00Z",
                  people: [owner], calendars: calendars)
        }
        let snapshot = Snapshot(generated: stamp, people: [person], events: [
            event("1", "a", ["private"]), event("2", "a", ["private", "home"]), event("3", "b", ["home"])
        ])
        func answer(_ id: String, _ date: Date) -> String {
            VoiceStatus.response(snapshot: snapshot, personID: id, hidden: ["private"],
                                 saved: true, now: date, calendar: calendar)
        }
        let text = answer("a", now)
        XCTAssertTrue(text.contains("Сохранённые данные"))
        XCTAssertTrue(text.contains("Анна"))
        XCTAssertTrue(text.hasSuffix("— 1."))
        XCTAssertFalse(text.contains("Секрет"))
        XCTAssertTrue(answer("missing", now).contains("Выберите"))
        XCTAssertTrue(answer("a", now.addingTimeInterval(9 * 86400)).contains("Нет данных"))
    }
}
