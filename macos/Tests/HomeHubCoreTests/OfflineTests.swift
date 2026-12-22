import Foundation
import XCTest
@testable import HomeHubCore

final class OfflineTests: XCTestCase {
    func testSnapshotCompatibilityAndPayload() throws {
        let old = try Snapshot.decode(Data("{}".utf8))
        XCTAssertNil(old.offlineScope)
        XCTAssertTrue(old.calendars.isEmpty)
        let json = #"{"offline_scope":"family","calendars":[{"key":"a","writable":true}],"events":[{"id":"1","uid":"uid1","revision":"rev","calendar":"a","start":"2026-01-01","end":"2026-01-02","title":"Test"}]}"#
        let snap = try Snapshot.decode(Data(json.utf8))
        XCTAssertEqual(snap.offlineScope, "family")
        XCTAssertEqual(snap.calendars.first?.writable, true)
        let event = try XCTUnwrap(snap.events.first)
        let command = OfflineCommand(scope: "family", action: .update, calendar: "a", original: event, title: "Test",
                                     start: event.start, end: event.end, allDay: true, location: "", people: [])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(command)) as? [String: Any])
        XCTAssertNil(body["people"])
        XCTAssertEqual(body["revision"] as? String, "rev")
        XCTAssertEqual(body["uid"] as? String, "uid1")
        XCTAssertEqual(body["offline_scope"] as? String, "family")
        XCTAssertTrue(OfflineChange(command).blocks(uid: "uid1", calendar: "a"))
    }

    func testDurabilityAndIsolation() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = OfflineJournal(folder: folder, server: "demo", connection: "A")
        XCTAssertTrue(try journal.read().isEmpty)
        let create = OfflineCommand(scope: "family", action: .create, calendar: "a", original: nil, title: "Test",
                                    start: "2026-02-01", end: "2026-02-02", allDay: true, location: "", people: ["p"])
        var change = OfflineChange(create)
        change.acceptedUID = "server"
        try journal.write([change])
        let loaded = try XCTUnwrap(journal.read().first)
        XCTAssertEqual(loaded.id, create.id)
        XCTAssertTrue(loaded.blocks(uid: "server", calendar: "a"))
        XCTAssertFalse(loaded.blocks(uid: "server", calendar: "b"))
        XCTAssertTrue(try OfflineJournal(folder: folder, server: "other", connection: "A").read().isEmpty)
        XCTAssertTrue(try OfflineJournal(folder: folder, server: "demo", connection: "B").read().isEmpty)
        change.conflict = "changed"
        try journal.write([change])
        XCTAssertEqual(try journal.read().first?.conflict, "changed")
        try journal.write([])
        XCTAssertTrue(try journal.read().isEmpty)
    }
}
