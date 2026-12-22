import Foundation

extension Agenda {
    /// Ключи — местная полночь. Окончание в 00:00 не занимает следующий день.
    public static func byDay(_ events: [Event], in interval: DateInterval, people: Set<String>,
                             calendar: Calendar = .current) -> [Date: [AgendaItem]] {
        var result: [Date: [AgendaItem]] = [:]
        for event in events where people.isEmpty || !people.isDisjoint(with: event.people) {
            guard let start = DateParse.parse(event.start, timeZone: calendar.timeZone),
                  let end = DateParse.parse(event.end, timeZone: calendar.timeZone),
                  start < interval.end, end >= start else { continue }
            let item = AgendaItem(event: event, start: start, end: end)
            var day = calendar.startOfDay(for: max(start, interval.start))
            let until = min(interval.end, end == start ? end.addingTimeInterval(1) : end)
            guard until > interval.start else { continue }
            while day < until {
                result[day, default: []].append(item)
                guard let next = calendar.date(byAdding: .day, value: 1, to: day), next > day else { break }
                day = next
            }
        }
        return result.mapValues { items in
            items.sorted { a, b in
                if a.event.allDay != b.event.allDay { return a.event.allDay }
                return a.start == b.start ? a.id < b.id : a.start < b.start
            }
        }
    }
}

extension Snapshot {
    /// См. snapshot.build: начало сегодняшнего дня на сервере плюс семь следующих дней.
    public func covers(_ date: Date, calendar: Calendar = .current) -> Bool {
        if let rangeStart, let rangeEnd,
           let first = DateParse.parse(rangeStart), let last = DateParse.parse(rangeEnd),
           let day = calendar.dateInterval(of: .day, for: date) {
            return day.start >= first && day.end <= last
        }
        guard let stamp = DateParse.parse(generated, timeZone: calendar.timeZone) else { return false }
        var server = Calendar(identifier: .gregorian)
        server.timeZone = calendar.timeZone
        let suffix = String(generated.suffix(6))
        if generated.hasSuffix("Z") { server.timeZone = .gmt }
        else if let sign = suffix.first, sign == "+" || sign == "-",
                let hours = Int(suffix.dropFirst().prefix(2)), let minutes = Int(suffix.suffix(2)),
                let zone = TimeZone(secondsFromGMT: (sign == "-" ? -1 : 1) * (hours * 3600 + minutes * 60)) {
            server.timeZone = zone
        }
        let start = server.startOfDay(for: stamp)
        guard let end = server.date(byAdding: .day, value: 8, to: start),
              let day = calendar.dateInterval(of: .day, for: date) else { return false }
        return day.start >= start && day.end <= end
    }
}
