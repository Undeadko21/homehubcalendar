import SwiftUI
import UserNotifications
import HomeHubCore

@MainActor
final class EventReminderStore: ObservableObject {
    static let shared = EventReminderStore()
    private static let key = "hh.eventReminders"
    private let prefix = "hh-local:"
    @Published private(set) var choices = UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:] {
        didSet { UserDefaults.standard.set(choices, forKey: Self.key) }
    }
    private var queue: Task<Void, Never>?
    private var generation = 0

    func reset() {
        generation += 1
        reconcile([], enabled: false, clearDelivered: true)
    }

    func choose(_ minutes: Int?, for item: AgendaItem, model: AppModel) async -> String? {
        guard Notifier.available else { return "Запустите установленное приложение." }
        let key = EventReminder.key(item.event)
        let current = generation
        if minutes != nil {
            do {
                guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                else { return "Разрешите уведомления календаря в системных настройках Mac." }
            } catch { return error.localizedDescription }
        }
        guard current == generation, let snap = model.snapshot,
              snap.events.contains(where: { $0.id == item.id }) else { return "Встреча изменилась. Выберите её заново." }
        if minutes != nil && !model.notify { return "Включите уведомления в настройках календаря." }
        choices[key] = minutes
        reconcile(snap.events, enabled: model.notify, reminders: snap.reminders, people: model.tripPeople)
        await queue?.value
        if minutes != nil && choices[key] != minutes { return "Не удалось поставить напоминание. Проверьте время встречи и разрешения." }
        return nil
    }

    // Не смешиваем локальные запросы с очередью сервера. Старая операция завершается до новой.
    func reconcile(_ events: [Event], enabled: Bool, reminders: [Reminder] = [], people: Set<String> = [], clearDelivered: Bool = false) {
        let plans = EventReminder.plans(events: events, choices: choices, now: Date()).filter { _, plan in
            !EventReminder.automatic(plan.event, minutes: plan.minutes, reminders: reminders, people: people)
        }
        let valid = plans.mapValues(\.minutes)
        if choices != valid { choices = valid }
        guard Notifier.available else { return }
        let previous = queue
        let current = generation
        queue = Task {
            await previous?.value
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests()
            let local = pending.filter { $0.identifier.hasPrefix(prefix) }
            let wanted = enabled ? Set(plans.keys.map { prefix + $0 }) : []
            center.removePendingNotificationRequests(withIdentifiers: local.map(\.identifier).filter { !wanted.contains($0) })
            if clearDelivered {
                let delivered = await center.deliveredNotifications()
                center.removeDeliveredNotifications(withIdentifiers: delivered.map { $0.request.identifier }.filter { $0.hasPrefix(prefix) })
            }
            guard enabled, current == generation else { return }
            for (id, plan) in plans {
                guard current == generation else { return }
                let identifier = prefix + id
                let content = UNMutableNotificationContent()
                content.title = plan.event.displayTitle
                content.body = plan.minutes == 0 ? "Начинается сейчас" : "Начало через \(plan.minutes) мин"
                content.sound = .default
                content.userInfo = ["fire": plan.fire.timeIntervalSince1970]
                if let old = local.first(where: { $0.identifier == identifier }),
                   old.content.userInfo["fire"] as? Double == plan.fire.timeIntervalSince1970,
                   old.content.title == content.title, old.content.body == content.body { continue }
                let delay = plan.fire.timeIntervalSinceNow
                guard delay > 0 else {
                    center.removePendingNotificationRequests(withIdentifiers: [identifier])
                    continue
                }
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
                do {
                    try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
                } catch {
                    center.removePendingNotificationRequests(withIdentifiers: [identifier])
                    if current == generation && choices[id] == plan.minutes { choices[id] = nil }
                }
            }
        }
    }
}

struct EventReminderButton: View {
    let item: AgendaItem
    @ObservedObject var model: AppModel
    @ObservedObject private var store = EventReminderStore.shared
    @State private var failure: String?
    @State private var busy = false

    var body: some View {
        let choice = store.choices[EventReminder.key(item.event)]
        Menu {
            if model.notify {
                ForEach([0, 5, 10, 15, 30, 60], id: \.self) { minutes in
                    let label = minutes == 0 ? "В момент начала" : "За \(minutes) мин"
                    let automatic = EventReminder.automatic(item.event, minutes: minutes,
                        reminders: model.snapshot?.reminders ?? [], people: model.tripPeople)
                    Button(automatic ? label + " · автоматически" : choice == minutes ? "✓ " + label : label) { change(minutes) }
                        .disabled(automatic || item.start.addingTimeInterval(-Double(minutes) * 60) <= Date())
                }
            } else {
                Text("Включите уведомления в настройках календаря")
            }
            if choice != nil {
                Divider()
                Button("Удалить напоминание") { change(nil) }
            }
        } label: {
            Image(systemName: choice == nil ? "bell" : "bell.fill")
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(busy)
        .help("Напомнить об этой встрече на Mac")
        .accessibilityLabel("Напоминание о встрече \(item.event.title)")
        .alert("Напоминание", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("Закрыть") { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private func change(_ minutes: Int?) {
        busy = true
        Task {
            failure = await store.choose(minutes, for: item, model: model)
            busy = false
        }
    }
}
