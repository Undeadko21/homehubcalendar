import SwiftUI
#if canImport(HomeHubCore)
import HomeHubCore
#endif

private struct Draft: Identifiable {
    let id = UUID()
    let scope: String
    let original: Event?
    let copy: OfflineChange?
    let calendars: [OfflineCalendar]
}

struct OfflineEditor: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Draft?
    @State private var discard: OfflineChange?

    private var calendars: [OfflineCalendar] {
        (model.snapshot?.calendars ?? []).filter {
            $0.writable == true && !(model.hiddenCalendars ?? []).contains($0.key)
        }
    }

    private var editable: [Event] {
        let keys = Set(calendars.map(\.key))
        return model.visibleEvents.filter { event in
            event.revision != nil && event.uid != nil && keys.contains(event.calendar ?? "")
        }.sorted { $0.start < $1.start }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("На устройстве") {
                    if let message = model.syncMessage { Text(message).foregroundStyle(.secondary) }
                    if model.changes.isEmpty { Text("Нет ожидающих изменений").foregroundStyle(.secondary) }
                    ForEach(model.changes) { change in queued(change) }
                    Button("Синхронизировать") { Task { await model.refresh() } }.disabled(model.sending != nil)
                }
                Section("События из последнего снимка") {
                    if let scope = model.snapshot?.offlineScope, !scope.isEmpty, !calendars.isEmpty {
                        Button { open(scope) } label: { Label("Новое событие", systemImage: "plus") }
                        Text("Редактировать и удалять можно отдельные события без повторов. Для отправки нужен доступ к серверу.")
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(editable) { event in
                            Button { open(scope, original: event) } label: {
                                VStack(alignment: .leading) {
                                    Text(event.displayTitle)
                                    Text(label(event.start, event.allDay)).font(.caption).foregroundStyle(.secondary)
                                }
                            }.disabled(model.changes.contains { $0.blocks(uid: event.uid, calendar: event.calendar ?? "") })
                        }
                    } else {
                        Text("Обновите снимок с сервера и проверьте наличие доступных для записи календарей.")
                    }
                }
            }
            .navigationTitle("Офлайн-изменения")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
        }
        .sheet(item: $draft) { item in ChangeForm(model: model, draft: item) }
        .alert("Убрать изменение с устройства?", isPresented: Binding(
            get: { discard != nil }, set: { if !$0 { discard = nil } }
        ), presenting: discard) { change in
            Button("Убрать", role: .destructive) { model.discard(change.id) }
            Button("Отмена", role: .cancel) {}
        } message: { _ in Text("Уже принятые сервером изменения сохранятся.") }
        #if os(macOS)
        .frame(width: 510, height: 520)
        #endif
    }

    private func open(_ scope: String, original: Event? = nil, copy: OfflineChange? = nil) {
        draft = Draft(scope: scope, original: original, copy: copy, calendars: calendars)
    }

    private func label(_ value: String, _ allDay: Bool) -> String {
        DateParse.parse(value)?.formatted(date: .abbreviated, time: allDay ? .omitted : .shortened) ?? value
    }

    private func queued(_ item: OfflineChange) -> some View {
        let cmd = item.command
        let busy = model.sending == item.id
        let action = cmd.action == .delete ? "Удаление" : cmd.action == .create ? "Создание" : "Правка"
        return VStack(alignment: .leading, spacing: 5) {
            Text(action + " · " + cmd.title).bold()
            Text(label(cmd.start, cmd.all_day)).font(.caption)
            if let error = item.conflict {
                Text(error).foregroundStyle(.orange)
                if let current = editable.first(where: { $0.uid == cmd.uid && $0.calendar == cmd.calendar }) {
                    Text("В снимке · " + current.displayTitle + " · " + label(current.start, current.allDay)).font(.caption)
                }
                if cmd.action != .delete && cmd.offline_scope == model.snapshot?.offlineScope && !calendars.isEmpty {
                    Button("Создать копию…") { open(cmd.offline_scope, copy: item) }
                }
            } else if item.acceptedUID != nil {
                Text("Принято сервером · ожидается запись в календарь").foregroundStyle(.secondary)
            } else {
                Text(busy ? "Отправляю…" : "Ждёт отправки").foregroundStyle(.secondary)
            }
            if item.acceptedUID == nil || item.conflict != nil {
                Button(item.conflict == nil ? "Убрать из очереди" : "Оставить серверную версию") { discard = item }
                    .disabled(busy)
            }
        }.buttonStyle(.borderless)
    }
}

private struct ChangeForm: View {
    @ObservedObject var model: AppModel
    let draft: Draft
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var place = ""
    @State private var start = Date()
    @State private var end = Date()
    @State private var allDay = false
    @State private var key = ""
    @State private var people = Set<String>()
    @State private var confirm = false
    @State private var error: String?
    @State private var prepared = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("Название", text: $title)
                TextField("Место", text: $place)
                Picker("Календарь", selection: $key) {
                    ForEach(draft.calendars, id: \.key) { cal in Text(cal.name ?? cal.key).tag(cal.key) }
                }.disabled(draft.original != nil)
                Toggle("Весь день", isOn: $allDay)
                DatePicker("Начало", selection: $start, displayedComponents: allDay ? [.date] : [.date, .hourAndMinute])
                DatePicker(allDay ? "Последний день" : "Конец", selection: $end, displayedComponents: allDay ? [.date] : [.date, .hourAndMinute])
                if draft.original == nil {
                    Section("Участники") {
                        ForEach(model.people) { person in
                            Toggle(person.name, isOn: Binding(get: { people.contains(person.id) }, set: { on in
                                if on { people.insert(person.id) } else { people.remove(person.id) }
                            }))
                        }
                    }
                } else {
                    Button("Удалить событие", role: .destructive) { confirm = true }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            .navigationTitle(draft.original == nil ? "Новое событие" : "Изменить событие")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("В очередь") { save(draft.original == nil ? .create : .update) }
                }
            }
            .alert("Удалить событие при синхронизации?", isPresented: $confirm) {
                Button("Удалить", role: .destructive) { save(.delete) }
                Button("Отмена", role: .cancel) {}
            }
            .onAppear { prepare() }
        }
        .interactiveDismissDisabled()
        #if os(macOS)
        .frame(width: 480, height: 500)
        #endif
    }

    private func prepare() {
        guard !prepared else { return }
        prepared = true
        let cmd = draft.copy?.command
        let event = draft.original
        key = event?.calendar ?? draft.calendars.first(where: { $0.key == cmd?.calendar })?.key ?? draft.calendars.first?.key ?? ""
        title = event?.title ?? cmd?.title ?? ""
        place = event?.location ?? cmd?.location ?? ""
        people = Set(cmd?.people ?? []).intersection(model.people.map(\.id))
        allDay = event?.allDay ?? cmd?.all_day ?? false
        start = DateParse.parse(event?.start ?? cmd?.start ?? "") ?? Date(timeIntervalSince1970: ceil(Date().timeIntervalSince1970 / 60) * 60)
        end = DateParse.parse(event?.end ?? cmd?.end ?? "") ?? start.addingTimeInterval(3600)
        if allDay { end = Calendar.current.date(byAdding: .day, value: -1, to: end) ?? start }
    }

    private func save(_ action: OfflineCommand.Action) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let calendar = Calendar(identifier: .gregorian)
        let first = allDay ? calendar.startOfDay(for: start) : start
        let last = allDay ? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end)) ?? end : end
        guard action == .delete || (!name.isEmpty && last > first) else {
            error = "Введите название и проверьте время окончания."
            return
        }
        let format = ISO8601DateFormatter()
        format.timeZone = .current
        if allDay { format.formatOptions = [.withFullDate] }
        let original = draft.original
        let deleting = action == .delete
        let cmd = OfflineCommand(scope: draft.scope, action: action, calendar: key, original: original,
            title: deleting ? original?.title ?? name : name,
            start: deleting ? original?.start ?? "" : format.string(from: first),
            end: deleting ? original?.end ?? "" : format.string(from: last),
            allDay: deleting ? original?.allDay ?? false : allDay, location: deleting ? "" : place, people: people.sorted())
        do {
            try model.enqueue(cmd, replacing: draft.copy?.id)
            dismiss()
        } catch { self.error = "Не удалось записать изменение. Проверьте подключение и свободное место." }
    }
}
