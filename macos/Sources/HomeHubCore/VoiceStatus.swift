#if os(macOS)
import Foundation

public enum VoiceStatus {
    public static func response(snapshot: Snapshot?, personID: String, hidden: Set<String>,
                                saved: Bool, now: Date, calendar: Calendar = .current) -> String {
        guard let snapshot else {
            return "Пока нет данных. Откройте Домашний календарь и проверьте подключение."
        }
        guard !personID.isEmpty, let person = snapshot.people.first(where: { $0.id == personID }) else {
            return "Выберите свой профиль в настройках Домашнего календаря в разделе Siri и Команды."
        }
        guard snapshot.covers(now, calendar: calendar),
              let day = calendar.dateInterval(of: .day, for: now),
              let stamp = DateParse.parse(snapshot.generated, timeZone: calendar.timeZone) else {
            return "Нет данных за сегодня. Обновите Домашний календарь."
        }
        let visible = snapshot.events.filter { $0.isVisible(hiding: hidden) }
        let count = Agenda.byDay(visible, in: day, people: [personID], calendar: calendar)[day.start]?.count ?? 0
        let time = Agenda.formatter("dd.MM, HH:mm", calendar.timeZone).string(from: stamp)
        let source = saved ? "Сохранённые данные" : "Данные"
        return "\(source) на \(time). Профиль — \(person.name). Событий за сегодня — \(count)."
    }
}
#endif
