import Foundation

struct Report {
    let title: String
    let lines: [String]
    var speech: String {
        let first = lines.prefix(3).map { String($0.prefix(140)) }
        let more = lines.count > 3 ? " Остальное на экране." : ""
        return ([title] + first).joined(separator: ". ") + more
    }
}

struct BirthdayFeed: Decodable {
    struct Widget: Decodable {
        struct Entry: Decodable { let text: String; let days: Int }
        let birthdays: [Entry]
    }
    let widget: Widget
}

struct Schedule {
    let snapshot: Snapshot
    let hidden: Set<String>
    let calendar: Calendar
    let now: Date
    var birthdayFeed: BirthdayFeed?

    func date(_ d: Date, _ format: String) -> String {
        Agenda.formatter(format, calendar.timeZone).string(from: d)
    }

    var today: Date { calendar.startOfDay(for: now) }
    func plus(_ n: Int, _ d: Date) -> Date { calendar.date(byAdding: .day, value: n, to: d)! }
    func person(_ id: String) -> String { snapshot.people.first { $0.id == id }?.name ?? "Не назначено" }
    func normalize(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "ё", with: "е")
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    func forms(_ name: String) -> Set<String> {
        let n = normalize(name)
        var variants = Set([n])
        guard n.count > 1 else { return variants }
        let stem = String(n.dropLast())
        switch n.last {
        case "я": variants.formUnion(["и","е","ю"].map { stem + $0 })
        case "а": variants.formUnion(["ы","и","е","у"].map { stem + $0 })
        case "й", "ь": variants.formUnion(["я","ю"].map { stem + $0 })
        default: variants.formUnion(["а","у"].map { n + $0 })
        }
        return variants
    }

    func reply(_ question: String, profile: String, day: Date? = nil) -> Report {
        var words = normalize(question).components(separatedBy: " ")
        func has(_ prefix: String) -> Bool { words.contains { $0.hasPrefix(prefix) } }
        func note(_ text: String) -> Report { Report(title: text, lines: []) }
        let family = has("семь") || has("семе") || has("всех") || has("общ")
        let birthdays = has("рождени")
        let pickup = has("заб") || has("встречает")
        let drop = has("отво") || has("вез") || has("отве")
        let rides = pickup || drop || has("поездк")
        let next = !birthdays && (has("следующ") || has("ближайш"))
        let live = has("сейчас")
        let pending = has("предварител") || has("неподтвержд") || has("подтверд")
        let matches = snapshot.people.filter { !forms($0.name).isDisjoint(with: words) }
        guard matches.count <= 1 else { return note("Выберите одного человека или всю семью.") }
        if let match = matches.first { words.removeAll(where: forms(match.name).contains) }
        let all = family || birthdays || (rides && matches.isEmpty)
        let id = matches.first?.id ?? profile
        if !all && !snapshot.people.contains(where: { $0.id == id }) {
            return note("Выберите профиль Siri в настройках календаря.")
        }
        var start = today
        var span = 1
        var fixed = true
        let months = "января февраля марта апреля мая июня июля августа сентября октября ноября декабря".components(separatedBy: " ")
        let weekdays = ["воскресенье","понедельник","вторник","среду","четверг","пятницу","субботу"]
        if let day { start = calendar.startOfDay(for: day) }
        else if has("выходн") {
            let w = calendar.component(.weekday, from: today)
            if w != 1 { start = plus(7 - w, today); span = 2 }
        } else if let i = words.firstIndex(where: months.contains), i > 0, let n = Int(words[i-1]),
                  let m = months.firstIndex(of: words[i]) {
            let year = words.indices.contains(i+1) ? Int(words[i+1]) : nil
            let y = year ?? calendar.component(.year, from: today) + (m == 0 && calendar.component(.month, from: today) == 12 ? 1 : 0)
            guard (1...31).contains(n), (1...9999).contains(y),
                  let d = calendar.date(from: DateComponents(year: y, month: m+1, day: n)),
                  calendar.component(.day, from: d) == n else { return note("Проверьте дату.") }
            start = d
            words.removeSubrange((i-1)...(year == nil ? i : i+1))
        } else if let w = weekdays.firstIndex(where: words.contains) {
            start = plus((w + 8 - calendar.component(.weekday, from: today)) % 7, today)
        } else if has("послезавтра") { start = plus(2, today) }
        else if has("завтра") { start = plus(1, today) }
        else if has("вчера") { start = plus(-1, today) }
        else if !has("сегодня") && !live { fixed = false }

        let stop = Set("что когда где как кто у на в по для мои моя мое меня мой мне какая какие какой какое ближайшая ближайшее следующий следующая следующее сейчас планы план события событие встречи встреча расписание сегодня завтра послезавтра вчера выходных выходные всех семьи семья семейные общие дела покажи расскажи найди найти поиск про будет запланировано".components(separatedBy: " ") + weekdays)
        let query = words.filter { !$0.isEmpty && !stop.contains($0) }.joined(separator: " ")
        let search = (!pending && !rides && !birthdays && !next && !live) ? query : ""
        if !fixed && (next || pending || birthdays || rides || !search.isEmpty) {
            while span < 8 && snapshot.covers(plus(span, today), calendar: calendar) { span += 1 }
        }
        guard snapshot.covers(start, calendar: calendar), snapshot.covers(plus(span-1, start), calendar: calendar) else {
            return note("В сохранённом расписании нет этой даты. Обновите календарь.")
        }
        let visible = snapshot.events.filter { e in
            guard e.isVisible(hiding: hidden) else { return false }
            if !all && (e.absent?.people?.contains(id) == true || !e.people.contains(id)) { return false }
            if has("общ") && Set(e.people).subtracting(e.absent?.people ?? []).count < 2 { return false }
            if pending && !e.tentative { return false }
            let title = normalize(e.title)
            if birthdays && !title.contains("рождени") && !e.title.contains("🎂") &&
                !title.contains("birthday") && !title.hasPrefix("др ") && !title.hasPrefix("д р ") { return false }
            return search.isEmpty || title.contains(search)
        }
        let byDay = Agenda.byDay(visible, in: DateInterval(start: start, end: plus(span, start)), people: [], calendar: calendar)
        var result = [String]()
        for offset in 0..<span {
            let d = plus(offset, start)
            for item in byDay[d] ?? [] {
                let e = item.event
                if next && (e.allDay || item.start <= now) { continue }
                if live && (e.allDay || item.start > now || item.end <= now) { continue }
                if !fixed && !live && !e.allDay && item.end <= now && !rides { continue }
                let prefix = span > 1 ? date(d, "d MMMM") + ", " : ""
                let time = e.allDay ? "Весь день" : (item.start < d ? "До " + date(item.end, "HH:mm") : date(item.start, "HH:mm"))
                let title = (e.tentative ? "Предварительно. " : "") + e.title
                if rides {
                    guard let escort = e.escort else { continue }
                    func leg(_ leg: ScheduleEscort.Leg?, _ action: String) {
                        guard let leg, leg.skip != true else { return }
                        let when = leg.window?.first.flatMap { DateParse.parse($0) }.map { date($0,"HH:mm") } ?? time
                        result.append(prefix + when + " · " + title + ". " + action + " — " + person(leg.person ?? ""))
                    }
                    if !pickup || drop { leg(escort.dropoff, "Отвозит") }
                    if !drop || pickup { leg(escort.pickup, "Забирает") }
                } else {
                    let names = all ? snapshot.people.filter { e.people.contains($0.id) && e.absent?.people?.contains($0.id) != true }.map(\.name).joined(separator: ", ") : ""
                    result.append(prefix + time + " · " + title + (names.isEmpty ? "" : " — " + names))
                }
                if next && !result.isEmpty { break }
            }
            if next && !result.isEmpty { break }
        }
        // У записей виджета нет идентификаторов источников. При фильтрах читаем только видимые события.
        if birthdays, hidden.isEmpty, let stamp = DateParse.parse(snapshot.generated) {
            for entry in birthdayFeed?.widget.birthdays ?? [] where entry.text.hasPrefix("🎂") {
                let d = plus(entry.days, calendar.startOfDay(for: stamp))
                let title = String(entry.text.dropFirst()).components(separatedBy: " — ").first?.trimmingCharacters(in: .whitespaces) ?? ""
                guard d >= start, d < plus(span, start), !title.isEmpty,
                      !result.contains(where: { normalize($0).contains(normalize(title)) }) else { continue }
                result.append(date(d, "d MMMM") + " · День рождения — " + title)
            }
        }
        let range = date(start, "d MMMM") + (span > 1 ? " – " + date(plus(span-1,start),"d MMMM") : "")
        let heading = (all ? "Семья" : person(id)) + ", " + range + (question.isEmpty && day == nil ? ". До конца дня" : "")
        return Report(title: heading, lines: result.isEmpty ? ["По этому запросу в сохранённых событиях ничего нет."] : result)
    }
}
