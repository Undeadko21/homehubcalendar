#if os(macOS)
import Foundation

/// У одиночной встречи меняется id при переносе. Для повторов нужен строго один экземпляр.
public enum EventReminder {
    public static func key(_ event: Event) -> String {
        if event.duty == nil, event.recurring == false, let uid = event.uid, !uid.isEmpty {
            return "uid:" + uid
        }
        return "event:" + event.id
    }

    public static func automatic(_ event: Event, minutes: Int, reminders: [Reminder], people: Set<String>) -> Bool {
        let id = "event:\(event.id):\(event.start):\(minutes)"
        return reminders.contains { $0.id == id && $0.kind == "event" && !people.isDisjoint(with: $0.people ?? []) }
    }

    public struct Plan {
        public let event: Event
        public let fire: Date
        public let minutes: Int
    }

    public static func plans(events: [Event], choices: [String: Int], now: Date) -> [String: Plan] {
        guard !choices.isEmpty else { return [:] }
        let matches = Dictionary(grouping: events.filter { choices[key($0)] != nil }, by: key)
        var result: [String: Plan] = [:]
        for (id, group) in matches {
            guard group.count == 1, let event = group.first, event.allowsReminder, !event.allDay,
                  let start = DateParse.parse(event.start), let minutes = choices[id],
                  [0, 5, 10, 15, 30, 60].contains(minutes) else { continue }
            let fire = start.addingTimeInterval(-Double(minutes) * 60)
            if fire > now { result[id] = Plan(event: event, fire: fire, minutes: minutes) }
        }
        return result
    }
}
#endif
