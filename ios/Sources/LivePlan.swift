import Foundation
import CryptoKit

struct LiveOptions: Codable, Equatable {
    var enabled = false
    var lead = 15
    var discreet = true
    var tentative = false
    var people = Set<String>()
    var excluded = Set<String>()
}

struct LiveEntry: Identifiable {
    let id: String
    let eventID: String
    let title: String
    let location: String
    let begin: Date
    let end: Date
    let trip: Bool
    let busy: Set<String>
    let names: String
    var conflict = false
    var maps: URL? {
        guard trip, !location.isEmpty, !location.contains("://") else { return nil }
        var c = URLComponents(string: "https://maps.apple.com/")
        c?.queryItems = [URLQueryItem(name: "daddr", value: location)]
        return c?.url
    }
}

enum LivePlan {
    static func entries(_ snapshot: Snapshot, hidden: Set<String>, options: LiveOptions, now: Date) -> [LiveEntry] {
        let excluded = hidden.union(options.excluded)
        let names = Dictionary(snapshot.people.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let duties = snapshot.reminders.filter { $0.kind == "duty" }
        var rows: [LiveEntry] = []
        func add(_ e: Event, key: String, title: String, start: Date, end: Date, people: [String], trip: Bool) {
            let recipients = people.filter { !(e.mutedPeople ?? []).contains($0) &&
                (options.people.isEmpty || options.people.contains($0)) }
            guard !recipients.isEmpty || (people.isEmpty && options.people.isEmpty),
                  end > now, end > start, start < now.addingTimeInterval(86400) else { return }
            let identity = [snapshot.offlineScope ?? "", key, String(start.timeIntervalSince1970)]
            let id = SHA256.hash(data: Data(identity.joined(separator: "\u{0}").utf8)).map { String(format: "%02x", $0) }.joined()
            rows.append(LiveEntry(id: id, eventID: e.id, title: title, location: e.location ?? "",
                                  begin: start, end: end, trip: trip, busy: e.countsAsBusy ? Set(recipients).subtracting(e.freePeople) : [],
                                  names: recipients.compactMap { names[$0] }.joined(separator: ", ")))
        }
        // Даже при выключенном показе поездок сервер присылает duty для назначенных водителей.
        // Восстанавливаем их только через видимое родительское событие.
        for e in snapshot.events where e.duty == nil && !e.allDay && e.isVisible(hiding: excluded) {
            guard e.absent == nil, e.allowsReminder, !e.tentative || options.tentative,
                  let start = DateParse.parse(e.start), let end = DateParse.parse(e.end) else { continue }
            add(e, key: e.id, title: e.displayTitle, start: start, end: end, people: e.people, trip: false)
            guard let escort = e.escort, escort.mode == "escort" else { continue }
            for role in ["dropoff", "pickup"] {
                let leg = role == "pickup" ? escort.pickup : escort.dropoff
                guard leg?.skip != true, let driver = leg?.person, let window = leg?.window,
                      window.count == 2, let arrival = DateParse.parse(window[0]),
                      let finish = DateParse.parse(window[1]) else { continue }
                let key = e.id + ":" + role
                let visible = snapshot.events.first { $0.duty != nil && $0.id == key }
                let reminder = duties.first { $0.id == "duty:" + key + ":" + ($0.start ?? "") }
                let travel = escort.travel
                let minutes = role == "pickup" ? (travel?.minutes ?? 0) + (travel?.buffer ?? 0) : 0
                let begin = arrival.addingTimeInterval(-TimeInterval(minutes) * 60)
                let label = (role == "dropoff" ? "Отвезти" : "Забрать") + " · " + e.title
                add(e, key: key, title: visible?.title ?? reminder?.title ?? label, start: begin,
                    end: max(finish, begin.addingTimeInterval(60)), people: [driver], trip: true)
            }
        }
        rows.sort { a, b in
            if a.begin != b.begin { return a.begin < b.begin }
            if a.trip != b.trip { return a.trip }
            return a.id < b.id
        }
        for i in rows.indices {
            let item = rows[i]
            rows[i].conflict = rows.contains {
                $0.id != item.id && $0.begin < item.end && item.begin < $0.end &&
                    !item.busy.isDisjoint(with: $0.busy)
            }
        }
        return rows
    }
}
