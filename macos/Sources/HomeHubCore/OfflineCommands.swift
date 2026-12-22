import Foundation
import CryptoKit

public struct OfflineCalendar: Codable, Hashable {
    public let key: String
    public let name: String?
    public let writable: Bool?
}

public struct OfflineCommand: Codable, Identifiable {
    public enum Action: String, Codable { case create, update, delete }
    public let id: UUID
    public let offline_scope: String
    public let action: Action
    public let calendar: String
    public let uid: String?
    public let revision: String?
    public let title: String
    public let start: String
    public let end: String
    public let all_day: Bool
    public let location: String
    public let people: [String]?

    public init(scope: String, action: Action, calendar: String, original: Event?, title: String,
                start: String, end: String, allDay: Bool, location: String, people: [String]) {
        self.id = UUID()
        self.offline_scope = scope
        self.action = action
        self.calendar = calendar
        self.uid = original?.uid
        self.revision = original?.revision
        self.title = title
        self.start = start
        self.end = end
        self.all_day = allDay
        self.location = location
        self.people = action == .create ? people : nil
    }
}

public struct OfflineChange: Codable, Identifiable {
    public var id: UUID { command.id }
    public let command: OfflineCommand
    public var conflict: String?
    public var acceptedUID: String?
    public func blocks(uid: String?, calendar: String) -> Bool {
        guard let uid, self.command.calendar == calendar else { return false }
        return uid == command.uid || uid == acceptedUID
    }
    public init(_ command: OfflineCommand) { self.command = command }
}

public struct OfflineJournal {
    private let file: URL
    public init(folder: URL, server: String, connection: String) {
        let digest = SHA256.hash(data: Data((server + "\n" + connection).utf8))
        let suffix = digest.map { String(format: "%02x", $0) }.joined()
        file = folder.appendingPathComponent("changes-" + suffix + ".json")
    }

    public func read() throws -> [OfflineChange] {
        do { return try JSONDecoder().decode([OfflineChange].self, from: Data(contentsOf: file)) }
        catch CocoaError.fileReadNoSuchFile { return [] }
    }

    public func write(_ changes: [OfflineChange]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(changes).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
