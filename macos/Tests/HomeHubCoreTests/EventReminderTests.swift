import Foundation
import XCTest
@testable import HomeHubCore

final class EventReminderTests: XCTestCase {
    let now = DateParse.parse("2026-11-23T09:00:00+05:00")!

    private func event(_ id: String, _ hour: Int, recurring: Bool = false) -> Event {
        let start = "2026-11-23T\(hour):00:00+05:00"
        return Event(id: id, title: "Звонок", start: start, end: start, uid: "demo", recurring: recurring)
    }

    func testAutomaticReminderMatchesPersonAndInterval() throws {
        let raw = #"{"reminders":[{"kind":"event","id":"event:a:2026-11-23T10:00:00+05:00:10","people":["p"],"title":"Звонок"}]}"#
        let reminders = try Snapshot.decode(Data(raw.utf8)).reminders
        XCTAssertTrue(EventReminder.automatic(event("a", 10), minutes: 10, reminders: reminders, people: ["p"]))
        XCTAssertFalse(EventReminder.automatic(event("a", 10), minutes: 5, reminders: reminders, people: ["p"]))
        XCTAssertFalse(EventReminder.automatic(event("a", 10), minutes: 10, reminders: reminders, people: ["q"]))
    }

    func testMovedMeetingAndDeletion() {
        let key = EventReminder.key(event("old", 10))
        let moved = event("new", 11)
        let choices = [key: 15]
        let plan = EventReminder.plans(events: [moved], choices: choices, now: now)[key]
        XCTAssertEqual(plan?.fire, now.addingTimeInterval(105 * 60))
        XCTAssertTrue(EventReminder.plans(events: [], choices: choices, now: now).isEmpty)
        XCTAssertTrue(EventReminder.plans(events: [moved], choices: [:], now: now).isEmpty)
        XCTAssertTrue(EventReminder.plans(events: [moved], choices: choices, now: now.addingTimeInterval(105 * 60)).isEmpty)
    }

    func testRecurringEventAndDuplicateUID() {
        let one = event("one", 10, recurring: true)
        let two = event("two", 11, recurring: true)
        let key = EventReminder.key(one)
        let plans = EventReminder.plans(events: [one, two], choices: [key: 0], now: now)
        XCTAssertEqual(plans.count, 1)
        XCTAssertEqual(plans[key]?.event.id, one.id)
        XCTAssertTrue(EventReminder.plans(events: [two], choices: [key: 0], now: now).isEmpty)
        let duplicated = [event("a", 10), event("b", 11)]
        XCTAssertTrue(EventReminder.plans(events: duplicated, choices: [EventReminder.key(duplicated[0]): 5], now: now).isEmpty)
    }
}
