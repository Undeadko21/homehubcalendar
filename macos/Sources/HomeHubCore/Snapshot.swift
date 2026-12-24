import Foundation

/// Снимок календаря: тот же JSON, что отдаёт сервер (`/api/snapshot`) и что лежит зашифрованным на Яндекс.Диске.
public struct Person: Codable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let color: String?
    public let emoji: String?
}

public struct Duty: Codable, Hashable {
    public let role: String
}

public struct ScheduleEscort: Codable, Hashable {
    public struct Leg: Codable, Hashable {
        public let skip: Bool?
        public let person: String?
        public let window: [String]?
    }
    public struct Travel: Codable, Hashable {
        public let minutes: Int?
        public let buffer: Int?
    }
    public let mode: String?
    public let dropoff: Leg?
    public let pickup: Leg?
    public let travel: Travel?
}

public struct ScheduleAbsence: Codable, Hashable {
    public let people: [String]?
}

public struct Event: Codable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let start: String
    public let end: String
    public let allDay: Bool
    public let location: String?
    public let people: [String]
    public let uid: String?
    public let revision: String?
    public let calendar: String?
    public let recurring: Bool?
    // Оформление и два независимых правила. Старые снимки сохраняют прежнее поведение.
    public let tentative: Bool
    public let countsAsBusy: Bool
    public let freePeople: [String]
    public let allowsReminder: Bool
    public let mutedPeople: [String]?
    public let escort: ScheduleEscort?
    public let absent: ScheduleAbsence?
    public var displayTitle: String { tentative ? "Предв. · " + title : title }
    public let calendars: [String]?
    public let duty: Duty?
    public let color: String?

    enum CodingKeys: String, CodingKey {
        case escort, absent, mutedPeople = "tentative_muted_people"
        case freePeople = "tentative_free_people"
        case tentative, countsAsBusy = "tentative_busy", allowsReminder = "tentative_remind"
        case id, uid, revision, calendar, recurring, title, start, end, allDay = "all_day", location, people, calendars, duty, color
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        uid = try c.decodeIfPresent(String.self, forKey: .uid)
        revision = try c.decodeIfPresent(String.self, forKey: .revision)
        calendar = try c.decodeIfPresent(String.self, forKey: .calendar)
        tentative = try c.decodeIfPresent(Bool.self, forKey: .tentative) ?? false
        freePeople = try c.decodeIfPresent([String].self, forKey: .freePeople) ?? []
        countsAsBusy = try c.decodeIfPresent(Bool.self, forKey: .countsAsBusy) ?? true
        mutedPeople = try c.decodeIfPresent([String].self, forKey: .mutedPeople)
        escort = try? c.decodeIfPresent(ScheduleEscort.self, forKey: .escort)
        absent = try? c.decodeIfPresent(ScheduleAbsence.self, forKey: .absent)
        allowsReminder = try c.decodeIfPresent(Bool.self, forKey: .allowsReminder) ?? true
        recurring = try c.decodeIfPresent(Bool.self, forKey: .recurring)
        title = try c.decode(String.self, forKey: .title)
        start = try c.decode(String.self, forKey: .start)
        end = try c.decodeIfPresent(String.self, forKey: .end) ?? start
        allDay = try c.decodeIfPresent(Bool.self, forKey: .allDay) ?? false
        location = try c.decodeIfPresent(String.self, forKey: .location)
        people = try c.decodeIfPresent([String].self, forKey: .people) ?? []
        calendars = try c.decodeIfPresent([String].self, forKey: .calendars)
        duty = try c.decodeIfPresent(Duty.self, forKey: .duty)
        color = try c.decodeIfPresent(String.self, forKey: .color)
    }

    public func isVisible(hiding hidden: Set<String>) -> Bool {
        guard let calendars, !calendars.isEmpty else { return true }
        return calendars.contains { !hidden.contains($0) }
    }

    public init(id: String, title: String, start: String, end: String, allDay: Bool = false,
                location: String? = nil, people: [String] = [], duty: Duty? = nil, color: String? = nil, calendars: [String]? = nil,
                uid: String? = nil, recurring: Bool? = nil) {
        mutedPeople = nil; escort = nil; absent = nil
        tentative = false; freePeople = []; countsAsBusy = true; allowsReminder = true
        self.revision = nil; self.calendar = nil
        self.uid = uid; self.recurring = recurring
        self.id = id; self.title = title; self.start = start; self.end = end
        self.allDay = allDay; self.location = location; self.people = people; self.duty = duty; self.color = color; self.calendars = calendars
    }
}

/// Что не закрыто в поездке (срочное напоминание): роль, кто назначен, кто свободен.
public struct TripNeed: Codable, Hashable {
    public let role: String
    public let person: String?
    public let free: [String]
}

/// Данные для кнопок «Отвезу я / Не могу» в уведомлении о поездке без водителя.
public struct Trip: Codable, Hashable {
    public let uid: String?
    public let occurrence: String?
    public let need: [TripNeed]
    public let names: [String: String]?
}

public struct Reminder: Codable, Hashable, Identifiable {
    public let id: String
    public let kind: String
    public let at: String?
    public let start: String?
    public let people: [String]?
    public let title: String
    public let text: String?
    public let trip: Trip?
}

public struct Snapshot: Codable {
    public let offlineScope: String?
    public let calendars: [OfflineCalendar]
    public let rangeStart: String?
    public let rangeEnd: String?
    public let generated: String
    public let people: [Person]
    public let events: [Event]
    public let reminders: [Reminder]

    enum CodingKeys: String, CodingKey { case offlineScope = "offline_scope", calendars, rangeStart = "range_start", rangeEnd = "range_end", generated, people, events, reminders }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        offlineScope = try c.decodeIfPresent(String.self, forKey: .offlineScope)
        calendars = try c.decodeIfPresent([OfflineCalendar].self, forKey: .calendars) ?? []
        rangeStart = try c.decodeIfPresent(String.self, forKey: .rangeStart)
        rangeEnd = try c.decodeIfPresent(String.self, forKey: .rangeEnd)
        generated = try c.decodeIfPresent(String.self, forKey: .generated) ?? ""
        people = try c.decodeIfPresent([Person].self, forKey: .people) ?? []
        events = try c.decodeIfPresent([Event].self, forKey: .events) ?? []
        reminders = try c.decodeIfPresent([Reminder].self, forKey: .reminders) ?? []
    }

    public init(generated: String = "", people: [Person] = [], events: [Event] = [], reminders: [Reminder] = []) {
        self.offlineScope = nil; self.calendars = []
        self.rangeStart = nil; self.rangeEnd = nil
        self.generated = generated; self.people = people; self.events = events; self.reminders = reminders
    }

    public static func decode(_ data: Data) throws -> Snapshot {
        try JSONDecoder().decode(Snapshot.self, from: data)
    }
}

public enum DateParse {
    /// Время из снимка: «2026-10-28T19:00:00+05:00», без пояса или просто дата (событие на весь день).
    public static func parse(_ s: String, timeZone: TimeZone = .current) -> Date? {
        let a = ISO8601DateFormatter()
        a.formatOptions = [.withInternetDateTime]
        if let d = a.date(from: s) { return d }
        let b = ISO8601DateFormatter()
        b.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = b.date(from: s) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        for fmt in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"] {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return d }
        }
        return nil
    }
}
