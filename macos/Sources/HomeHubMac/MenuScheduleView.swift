import AppKit
import SwiftUI
import HomeHubCore
import WebKit

private struct MonthRequest: Equatable {
    let month: Date
    let revision: Int
    let updated: Date?
    let base: URL?
}

private struct MonthData {
    let request: MonthRequest
    let events: [Event]
    let meetings: [String: URL]
}

struct MenuScheduleView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var selection: Date?
    @State private var loaded: MonthData?
    @State private var failed: MonthRequest?
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.firstWeekday = 2
        c.locale = Locale(identifier: "ru_RU")
        return c
    }
    private var day: Date { calendar.startOfDay(for: selection ?? model.now) }
    private var month: DateInterval { calendar.dateInterval(of: .month, for: day)! }
    private var request: MonthRequest {
        MonthRequest(month: month.start, revision: model.revision, updated: model.lastUpdate, base: model.webBase)
    }

    var body: some View {
        let data = loaded?.request == request ? loaded : nil
        let events = data?.events.filter { $0.isVisible(hiding: model.hiddenCalendars ?? []) } ?? model.visibleEvents
        let days = Agenda.byDay(events, in: month, people: model.menuPeople, calendar: calendar)
        let covered = model.snapshot?.covers(day, calendar: calendar) == true
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(month.start, format: .dateTime.month(.wide).year().locale(Locale(identifier: "ru_RU")))
                    .font(.headline)
                Spacer()
                Button { move(.month, -1) } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("Предыдущий месяц")
                Button("Сегодня") { selection = nil }.keyboardShortcut("t")
                Button { move(.month, 1) } label: { Image(systemName: "chevron.right") }
                    .accessibilityLabel("Следующий месяц")
            }
            grid(days)
            Divider()
            HStack {
                Button { move(.day, -1) } label: { Image(systemName: "chevron.left") }
                    .keyboardShortcut(.leftArrow, modifiers: []).accessibilityLabel("Предыдущий день")
                Text(day, format: .dateTime.weekday(.wide).day().month(.wide).locale(Locale(identifier: "ru_RU")))
                    .font(.headline)
                Button { move(.day, 1) } label: { Image(systemName: "chevron.right") }
                    .keyboardShortcut(.rightArrow, modifiers: []).accessibilityLabel("Следующий день")
                Spacer()
                Button {
                    model.requestQuickEvent(on: day)
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                } label: { Label("Событие", systemImage: "plus") }
                .keyboardShortcut("n")
            }
            let items = days[day] ?? []
            if data == nil && !covered {
                Text(!items.isEmpty ? "Загружена часть расписания" : request.base == nil || failed == request
                     ? "Нет данных за этот день. Откройте календарь и проверьте подключение."
                     : "Загружаю расписание…").font(.callout).foregroundStyle(.secondary)
            } else if items.isEmpty {
                Text("Событий нет").foregroundStyle(.secondary)
            }
            if !items.isEmpty {
                let list = VStack(alignment: .leading, spacing: 10) {
                        ForEach(items) { item in
                            row(item, meeting: data?.meetings[item.id] ?? MenuEvent.meetingURL(in: item.event.location ?? ""))
                        }
                }.padding(.trailing, 5)
                if items.count <= 3 { list }
                else { ScrollView { list }.frame(height: 174).id(day) }
            }
        }
        .controlSize(.small)
        .task(id: request) { await fetch(request, range: month) }
        .onDisappear { loaded = nil; failed = nil }
    }

    private func move(_ component: Calendar.Component, _ delta: Int) {
        selection = calendar.date(byAdding: component, value: delta, to: day)
    }

    private func grid(_ days: [Date: [AgendaItem]]) -> some View {
        let offset = (calendar.component(.weekday, from: month.start) + 5) % 7
        let count = calendar.range(of: .day, in: .month, for: day)!.count
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 2) {
            ForEach(["Пн","Вт","Ср","Чт","Пт","Сб","Вс"], id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
            ForEach(0..<(offset + count), id: \.self) { index in
                if index < offset {
                    Color.clear.frame(height: 27)
                } else if let date = calendar.date(byAdding: .day, value: index - offset, to: month.start) {
                    let chosen = date == day
                    let today = calendar.isDate(date, inSameDayAs: model.now)
                    let busy = days[date] != nil
                    Button { selection = date } label: {
                        VStack(spacing: 1) {
                            Text(String(index - offset + 1)).fontWeight(today ? .bold : .regular)
                            Circle().frame(width: 4, height: 4).opacity(busy ? 1 : 0)
                        }
                        .frame(maxWidth: .infinity).frame(height: 27)
                        .foregroundStyle(chosen ? Color.white : today ? Color.accentColor : Color.primary)
                        .background(chosen ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(date, style: .date))
                    .accessibilityValue(busy ? "Есть события" : "")
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
        }
    }

    private func row(_ item: AgendaItem, meeting: URL?) -> some View {
        let event = item.event
        let ongoing = !event.allDay && item.start <= model.now && model.now < item.end
        let names = model.people.filter { event.people.contains($0.id) }.map(\.name).joined(separator: ", ")
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                if event.allDay { Text("Весь день").font(.caption) }
                else {
                    Text(item.start, style: .time).fontWeight(.semibold)
                    Text(item.end, style: .time).font(.caption)
                }
            }.monospacedDigit().foregroundStyle(ongoing ? Color.accentColor : Color.secondary)
                .frame(width: 65, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.displayTitle).lineLimit(2).help(event.displayTitle)
                if !names.isEmpty { Text(names).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
            if let meeting {
                Button { NSWorkspace.shared.open(meeting) } label: { Image(systemName: "video.fill") }
                    .help("Подключиться · " + (meeting.host ?? "")).accessibilityLabel("Подключиться к встрече")
            }
            if event.allowsReminder && !event.allDay && item.start > model.now && model.visibleEvents.contains(where: { $0.id == item.id && $0.start == event.start && $0.allowsReminder }) {
                EventReminderButton(item: item, model: model)
            }
        }.frame(minHeight: 36)
    }

    // Данные за пределами снимка нужны только при открытом меню.
    private func fetch(_ key: MonthRequest, range: DateInterval) async {
        loaded = nil
        failed = nil
        guard let base = key.base, var url = URLComponents(url: base.appendingPathComponent("api/events"),
                                                          resolvingAgainstBaseURL: false) else { return }
        let formatter = ISO8601DateFormatter()
        url.queryItems = [URLQueryItem(name: "start", value: formatter.string(from: range.start)),
                          URLQueryItem(name: "end", value: formatter.string(from: range.end))]
        guard let endpoint = url.url else { return }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        config.httpCookieStorage?.setCookies(cookies, for: endpoint, mainDocumentURL: base)
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.data(from: endpoint)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let results = try JSONDecoder().decode([MenuEvent].self, from: bytes)
            guard !Task.isCancelled, key == request else { return }
            var links: [String: URL] = [:]
            for result in results { links[result.event.id] = result.meeting }
            loaded = MonthData(request: key, events: results.map(\.event), meetings: links)
        } catch {
            if !Task.isCancelled && key == request { failed = key }
        }
    }
}
