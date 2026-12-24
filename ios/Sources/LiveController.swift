import SwiftUI
import ActivityKit

@MainActor
final class LiveController: ObservableObject {
    @Published var options: LiveOptions {
        didSet {
            if let data = try? JSONEncoder().encode(options) {
                UserDefaults.standard.set(data, forKey: "live.options")
            }
        }
    }
    @Published private(set) var status = ""
    private var generation = 0
    private var revision = 0
    private var scope = UserDefaults.standard.string(forKey: "live.scope")
    @Published var locked = UserDefaults.standard.bool(forKey: "live.locked") {
        didSet { UserDefaults.standard.set(locked, forKey: "live.locked") }
    }

    init() {
        let data = UserDefaults.standard.data(forKey: "live.options") ?? Data()
        options = (try? JSONDecoder().decode(LiveOptions.self, from: data)) ?? LiveOptions()
    }

    func entries(_ model: AppModel) -> [LiveEntry] {
        guard options.enabled, !locked, model.revision == revision, let snap = model.snapshot, snap.offlineScope == scope else { return [] }
        return LivePlan.entries(snap, hidden: model.hiddenCalendars ?? [], options: options, now: Date())
    }

    func sync(_ model: AppModel, foreground: Bool) async {
        guard #available(iOS 17, *) else { return }
        if revision != model.revision || (model.snapshot != nil && scope != model.snapshot?.offlineScope) {
            revision = model.revision
            scope = model.snapshot?.offlineScope
            UserDefaults.standard.set(scope, forKey: "live.scope")
            options = LiveOptions()
        }
        generation += 1
        let ticket = generation
        typealias Card = Activity<CalendarActivity>
        let now = Date()
        let enabled = options.enabled && !locked && ActivityAuthorizationInfo().areActivitiesEnabled
        let lead = TimeInterval(options.lead * 60)
        let choices = enabled ? entries(model) : []
        let eligible = choices.filter { $0.begin.addingTimeInterval(-lead) <= now }
        var wanted = Array(eligible.prefix(2))
        if #available(iOS 26, *) {
            wanted += choices.filter { $0.begin.addingTimeInterval(-lead) > now }.prefix(2)
        }
        let existing = Card.activities
        var retained = Set<String>()
        var failed = false
        for card in existing {
            guard generation == ticket else { return }
            let key = card.attributes.key
            guard let item = wanted.first(where: { $0.id == key }),
                  card.attributes.planned == item.begin.addingTimeInterval(-lead),
                  retained.insert(key).inserted else {
                await card.end(nil, dismissalPolicy: .immediate)
                continue
            }
            let content = payload(item, now: now)
            if card.content.state != content.state {
                await card.update(content)
            }
        }
        guard generation == ticket else { return }
        if foreground && UIApplication.shared.applicationState == .active {
            for item in wanted where !retained.contains(item.id) {
                let start = item.begin.addingTimeInterval(-lead)
                let attributes = CalendarActivity(key: item.id, planned: start)
                let content = payload(item, now: now)
                do {
                    if start <= now {
                        _ = try Card.request(attributes: attributes, content: content, pushType: nil)
                    } else if #available(iOS 26, *) {
                        let alert = AlertConfiguration(title: "Календарь", body: "Скоро начало", sound: .default)
                        _ = try Card.request(attributes: attributes, content: content, pushType: nil,
                                             style: .standard, alertConfiguration: alert, start: start)
                    } else { continue }
                    retained.insert(item.id)
                } catch { failed = true }
            }
        }
        if !options.enabled { status = "" }
        else if locked { status = "Войдите в календарь." }
        else if !enabled { status = "Разрешите Live Activities в настройках iOS." }
        else if failed { status = "iOS не разрешила часть карточек. Проверьте разрешения и расширение виджета." }
        else if retained.isEmpty { status = "Нет подходящих событий для показа." }
        else { status = "Активных и запланированных карточек — " + String(retained.count) }
    }

    @available(iOS 17, *)
    private func payload(_ row: LiveEntry, now: Date) -> ActivityContent<CalendarActivity.ContentState> {
        let state = CalendarActivity.ContentState(
            title: options.discreet ? (row.trip ? "Поездка" : "Встреча") : String(row.title.prefix(120)),
            people: options.discreet ? "" : String(row.names.prefix(80)),
            begin: row.begin, end: row.end, trip: row.trip, conflict: row.conflict,
            route: options.discreet ? nil : row.maps, underway: now >= row.begin)
        // Когда наступает время начала, iOS инвалидирует фазу ожидания даже без запуска приложения.
        return ActivityContent(state: state, staleDate: state.underway ? row.end : row.begin, relevanceScore: row.trip ? 100 : 50)
    }
}

struct LiveSettings: View {
    @ObservedObject var model: AppModel
    @ObservedObject var live: LiveController

    var body: some View {
        Form {
            Section {
                Toggle("Показывать на экране блокировки", isOn: $live.options.enabled)
                if live.options.enabled {
                    Text(live.status).font(.footnote).foregroundStyle(.secondary)
                    Picker("Показывать за", selection: $live.options.lead) {
                        ForEach([5, 10, 15, 30], id: \.self) { Text("\($0) мин").tag($0) }
                    }
                    Toggle("Скрывать имена, названия и маршрут", isOn: $live.options.discreet)
                    Toggle("Предварительные встречи", isOn: $live.options.tentative)
                }
            } footer: {
                if #available(iOS 26, *) {
                    Text("Ближайшие две карточки планируются на сутки вперёд при открытом приложении. iOS уведомит о начале. Изменения расписания попадут на экран после обновления календаря.")
                } else {
                    Text("Откройте приложение незадолго до события. Планирование заранее доступно с iOS 26.")
                }
            }
            if live.options.enabled {
                Section("Люди") {
                    ForEach(model.people) { person in
                        Toggle(person.name, isOn: membership(person.id, in: $live.options.people))
                    }
                    Text("Если никто не выбран, показываются события всех. Для поездок учитывается водитель.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Календари") {
                    ForEach(model.snapshot?.calendars ?? [], id: \.key) { cal in
                        let hidden = model.hiddenCalendars?.contains(cal.key) == true
                        Toggle(cal.name ?? cal.key, isOn: hidden ? .constant(false) :
                            membership(cal.key, in: $live.options.excluded, invert: true))
                            .disabled(hidden)
                    }
                    Text("Скрытые на iPhone календари исключены.").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }.navigationTitle("Live Activities")
    }

    private func membership(_ id: String, in values: Binding<Set<String>>, invert: Bool = false) -> Binding<Bool> {
        Binding(get: { values.wrappedValue.contains(id) != invert }, set: { on in
            var set = values.wrappedValue
            if on != invert { set.insert(id) } else { set.remove(id) }
            values.wrappedValue = set
        })
    }
}
