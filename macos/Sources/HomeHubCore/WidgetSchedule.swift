import Foundation

public enum WidgetSchedule {
    /// Текущая неделя виджета всегда показывает семь дней, начиная с сегодняшнего.
    /// Для месяца неделя начинается с понедельника. nil обозначает отступ перед первым числом.
    public static func dates(now: Date, month: Bool, calendar: Calendar = .current) -> [Date?] {
        let start = calendar.startOfDay(for: now)
        if month, let range = calendar.range(of: .day, in: .month, for: start),
           let first = calendar.dateInterval(of: .month, for: start)?.start {
            let leading = (calendar.component(.weekday, from: first) + 5) % 7
            return Array(repeating: nil, count: leading) + (0..<range.count).map {
                calendar.date(byAdding: .day, value: $0, to: first)
            }
        }
        return (0..<7).map { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    /// Интервалы от 30 минут для выбранных людей, с 08:00 до 22:00 по местному времени.
    public static func gaps(_ items: [AgendaItem], on day: Date, now: Date, people: Set<String> = [], calendar: Calendar = .current) -> [DateInterval] {
        let busy = items.filter { item in
            let event = item.event
            guard event.countsAsBusy else { return false }
            guard !event.freePeople.isEmpty else { return true }
            return event.people.contains { (people.isEmpty || people.contains($0)) && !event.freePeople.contains($0) }
        }
        guard let morning = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: day),
              let evening = calendar.date(bySettingHour: 22, minute: 0, second: 0, of: day),
              !busy.contains(where: { $0.event.allDay }) else { return [] }
        var result = [DateInterval]()
        var cursor = max(morning, Date(timeIntervalSince1970: ceil(now.timeIntervalSince1970 / 60) * 60))
        func gap(until end: Date) {
            if end.timeIntervalSince(cursor) >= 1800 { result.append(DateInterval(start: cursor, end: end)) }
        }
        for item in busy.sorted(by: { $0.start < $1.start }) where item.end > cursor && item.end > item.start {
            if item.start >= evening { break }
            gap(until: item.start)
            cursor = max(cursor, item.end)
        }
        gap(until: evening)
        return result
    }
}
