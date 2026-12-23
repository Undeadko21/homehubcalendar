import SwiftUI
import AppKit
import HomeHubCore

/// Виджет на рабочем столе: окно без рамки под всеми окнами, на всех рабочих столах.
/// Размер — пресеты или произвольно (тянуть за край), положение запоминается.
enum WidgetSize: String, CaseIterable, Identifiable {
    case small, medium, large, wide
    var id: String { rawValue }
    var title: String {
        switch self { case .small: return "Маленький"; case .medium: return "Средний"; case .large: return "Большой"; case .wide: return "Две колонки" }
    }
    var size: NSSize {
        switch self {
        case .small: return NSSize(width: 230, height: 170)
        case .medium: return NSSize(width: 340, height: 250)
        case .large: return NSSize(width: 340, height: 460)
        case .wide: return NSSize(width: 560, height: 300)
        }
    }
}

extension Notification.Name {
    static let widgetResize = Notification.Name("hh.widget.resize")
}

private enum WidgetPeriod: String, CaseIterable {
    case day = "День", week = "7 дней", month = "Месяц"
}

struct DesktopWidgetView: View {
    /// Тесты рисуют виджет в картинку (ImageRenderer): окно-обёртка NSViewRepresentable там не рисуется, поэтому её отключают.
    static var rendering = false
    @ObservedObject var model: AppModel
    @AppStorage("widget.scale") private var scale = 1.0
    @AppStorage("widget.opacity") private var opacity = 0.85
    @AppStorage("widget.period") private var period = WidgetPeriod.day
    @AppStorage("widget.free") private var free = false
    @State private var selected: Date?
    @AppStorage("widget.details") private var details = true
    @Environment(\.openWindow) private var openWindow

    @Environment(\.colorScheme) private var scheme

    private var head: String {
        let f = DateFormatter(); f.locale = Locale(identifier: "ru_RU"); f.dateFormat = "EEEE, d MMMM"
        let s = f.string(from: model.now)
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.height < 140
            let twoCols = geo.size.width >= 420
            let cal = Calendar.current
            let today = model.now
            let tomorrow = cal.date(byAdding: .day, value: 1, to: today) ?? today
            VStack(alignment: .leading, spacing: 6) {
                if !compact {
                    HStack {
                        Text(head).font(.system(size: 14 * scale, weight: .bold)).foregroundStyle(.red)
                        Spacer()
                        if model.source == .cache { Image(systemName: "wifi.slash").font(.caption).foregroundStyle(.secondary) }
                    }
                }
                if !model.configured {
                    Spacer()
                    Text("Подключите календарь в настройках")
                        .font(.system(size: 13 * scale)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    Spacer()
                } else if period != .day {
                    overview(height: geo.size.height, compact: compact, wide: twoCols)
                } else if twoCols {
                    HStack(alignment: .top, spacing: 12) {
                        column(today, height: geo.size.height, compact: compact, wide: true)
                        column(tomorrow, height: geo.size.height, compact: compact, wide: true)
                    }
                } else {
                    // Узкий виджет: сегодня, а если день закончился — завтра.
                    let day = !free && covered(today) && items(on: today).isEmpty && covered(tomorrow) ? tomorrow : today
                    column(day, height: geo.size.height, compact: compact, wide: geo.size.width > 260)
                }
            }
            .padding(compact ? 8 : 14)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.regularMaterial)
                .opacity(opacity)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .background { if !DesktopWidgetView.rendering { WidgetWindowConfigurator() } }
        .onTapGesture(count: 2) { NSApp.activate(ignoringOtherApps: true); openWindow(id: "main") }
        .contextMenu {
            Button("Обновить") { Task { await model.refresh() } }
            Picker("Период", selection: $period) {
                ForEach(WidgetPeriod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Toggle("Свободно от 30 мин · 08–22", isOn: $free)
            Menu("Прозрачность фона") {
                ForEach([0, 15, 35, 60, 100], id: \.self) { percent in
                    Button {
                        opacity = 1 - Double(percent) / 100
                    } label: {
                        if abs(opacity - (1 - Double(percent) / 100)) < 0.001 {
                            Label("\(percent)%", systemImage: "checkmark")
                        } else { Text("\(percent)%") }
                    }
                }
            }
            Menu("Размер") {
                ForEach(WidgetSize.allCases) { s in
                    Button(s.title) { NotificationCenter.default.post(name: .widgetResize, object: s) }
                }
            }
            Button("Открыть календарь") { NSApp.activate(ignoringOtherApps: true); openWindow(id: "main") }
            Divider()
            Button("Скрыть виджет") {
                UserDefaults.standard.set(false, forKey: "widget.on")
                NSApp.windows.first { $0.identifier?.rawValue == "hh-widget" }?.close()
            }
        }
    }

    private func covered(_ day: Date) -> Bool {
        model.snapshot?.covers(day) == true
    }

    private func items(on day: Date) -> [AgendaItem] {
        let calendar = Calendar.current
        guard let interval = calendar.dateInterval(of: .day, for: day) else { return [] }
        return (Agenda.byDay(model.visibleEvents, in: interval, people: model.menuPeople)[interval.start] ?? [])
            .filter { $0.event.allDay || $0.end > model.now || interval.start > model.now }
    }

    private func overview(height: CGFloat, compact: Bool, wide: Bool) -> some View {
        let cal = Calendar.current
        let month = period == .month
        let dates = WidgetSchedule.dates(now: model.now, month: month)
        let days = dates.compactMap { $0 }
        let current = cal.startOfDay(for: model.now)
        let focus = selected.flatMap { days.contains($0) && (covered($0) || !items(on: $0).isEmpty) ? $0 : nil } ?? current
        let end = cal.date(byAdding: .day, value: 1, to: days.last ?? current) ?? current
        let range = DateInterval(start: days.first ?? current, end: end)
        let grouped = Agenda.byDay(model.visibleEvents, in: range, people: model.menuPeople)
        let rows = (dates.count + 6) / 7
        let gridHeight = month ? min(height - (compact ? 18 : 58), CGFloat(rows) * 29 + 16) : 42
        let labels = ["ПН", "ВТ", "СР", "ЧТ", "ПТ", "СБ", "ВС"]
        let first = month ? 0 : (cal.component(.weekday, from: current) + 5) % 7
        let cellHeight = (gridHeight - 14) / CGFloat(rows)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 1), count: 7)
        let grid = LazyVGrid(columns: columns, spacing: 0) {
            ForEach(0..<7, id: \.self) { i in
                Text(labels[(first + i) % 7]).font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
            ForEach(dates.indices, id: \.self) { i in
                if let day = dates[i] {
                    dateCell(day, focus: focus, count: grouped[day]?.count ?? 0, height: cellHeight)
                } else { Color.clear.frame(height: 1) }
            }
        }
        let remaining = height - (compact ? 16 : 54) - gridHeight
        return Group {
            if wide {
                HStack(alignment: .top, spacing: 12) {
                    grid
                    column(focus, height: height, compact: compact, wide: true)
                }
            } else {
                grid
                if remaining > 62 {
                    column(focus, height: remaining, compact: true, wide: false)
                } else if remaining > 18 {
                    summary(focus)
                }
            }
        }
    }

    private func dateCell(_ day: Date, focus: Date, count: Int, height: CGFloat) -> some View {
        let available = count > 0 || covered(day)
        let active = day == focus && available
        let size = max(8, min(14 * scale, height - 4))
        let font = Font.system(size: size, weight: count > 0 ? .bold : .regular)
        let color = active ? Color.accentColor : Color.clear
        let tip = available ? "Событий: \(count)" : "Нет данных"
        return Button { selected = day } label: {
            Text(dayNumber(day)).font(font)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .foregroundStyle(active ? Color.white : Color.primary)
                .background(RoundedRectangle(cornerRadius: 5).fill(color))
        }
        .buttonStyle(.plain)
        .disabled(!available)
        .opacity(available ? 1 : 0.35)
        .help(tip)
    }

    private func summary(_ day: Date) -> some View {
        let list = items(on: day)
        let slot = WidgetSchedule.gaps(list, on: day, now: model.now, people: model.menuPeople).first
        let next = free ? (slot.map { slotLabel($0) } ?? "Нет окон") : (list.first?.event.displayTitle ?? "Событий нет")
        return Text(covered(day) ? dayNumber(day) + " · " + next : (!free && !list.isEmpty ? "Частично · " + next : "Нет данных"))
            .font(.caption).lineLimit(1)
    }

    private func slotLabel(_ slot: DateInterval) -> String {
        let style = Date.FormatStyle.dateTime.hour(.twoDigits(amPM: .omitted)).minute().locale(Locale(identifier: "ru_RU"))
        return slot.start.formatted(style) + "–" + slot.end.formatted(style)
    }

    /// Колонка дня: заголовок («СЕГОДНЯ» + число) и плашки событий.
    private func column(_ day: Date, height: CGFloat, compact: Bool, wide: Bool) -> some View {
        let list = items(on: day)
        let rowH = 40.0 * scale
        let room = max(1, Int((height - (compact ? 40 : 96)) / rowH))
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(columnTitle(day, today: model.now)).font(.system(size: 10.5 * scale, weight: .bold)).foregroundStyle(.secondary)
                Text(dayNumber(day)).font(.system(size: 20 * scale, weight: .semibold, design: .rounded))
                    .foregroundStyle(Calendar.current.isDateInToday(day) ? Color.red : Color.primary)
                if !covered(day) && !list.isEmpty { Text("Частично").font(.caption2) }
            }
            if !covered(day) && (free || list.isEmpty) {
                Text(list.isEmpty ? "Нет данных" : "Нет данных за полный день").font(.caption).foregroundStyle(.secondary)
            } else if free {
                let gaps = WidgetSchedule.gaps(list, on: day, now: model.now, people: model.menuPeople)
                if gaps.isEmpty {
                    Text("Нет окон от 30 мин").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("СВОБОДНО").font(.caption2.bold()).foregroundStyle(.secondary)
                    ForEach(gaps.prefix(room), id: \.start) { gap in
                        Text(slotLabel(gap)).font(.system(size: 13 * scale, weight: .medium)).monospacedDigit()
                    }
                    if gaps.count > room { Text("ещё \(gaps.count - room)").font(.caption) }
                }
            } else if list.isEmpty {
                Text("Событий нет").font(.system(size: 12 * scale)).foregroundStyle(.secondary).padding(.top, 2)
            } else {
                ForEach(Array(list.prefix(room).enumerated()), id: \.offset) { _, it in
                    chip(it.event, start: it.event.allDay ? nil : it.start, end: it.end, wide: wide)
                }
                if list.count > room {
                    Text("ещё \(list.count - room)").font(.system(size: 11 * scale)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// Плашка как в виджете iPhone: тонированная заливка, цветная полоса слева, название и время цветом календаря.
    private func chip(_ e: Event, start: Date?, end: Date?, wide: Bool) -> some View {
        let who = e.people.compactMap { id in model.people.first { $0.id == id } }
        let hex = e.color ?? who.first?.color
        let isNow = start.map { $0 <= model.now && model.now < (end ?? $0) } ?? false
        let c = chipColors(hex, dark: scheme == .dark, strong: isNow)
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        let time = start.map { s in f.string(from: s) + (end.map { " — " + f.string(from: $0) } ?? "") } ?? "весь день"
        let sub = ([who.map { $0.name }.joined(separator: ", ")] + [e.location ?? ""]).filter { !$0.isEmpty }.joined(separator: " · ")
        return HStack(spacing: 0) {
            EventStripe(color: c.bar, tentative: e.tentative)
            VStack(alignment: .leading, spacing: 0) {
                Text(e.title).accessibilityLabel(e.tentative ? "Предварительно, " + e.title : e.title).font(.system(size: 13 * scale, weight: .semibold)).lineLimit(1)
                Text(time).font(.system(size: 11.5 * scale)).opacity(0.85).lineLimit(1)
                if details && wide && !sub.isEmpty {
                    Text(sub).font(.system(size: 10.5 * scale)).opacity(0.7).lineLimit(1)
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 3)
            Spacer(minLength: 0)
        }
        .foregroundStyle(c.text)
        .background(c.fill.opacity(e.tentative ? 0.6 : 1))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Превращает окно SwiftUI в виджет: без заголовка, прозрачное, на уровне рабочего стола, на всех рабочих столах.
struct WidgetWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { [weak v] in
            guard let w = v?.window else { return }
            configure(w)
            context.coordinator.observe(w)
        }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator() }

    private func configure(_ w: NSWindow) {
        w.identifier = NSUserInterfaceItemIdentifier("hh-widget")
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.styleMask.insert(.fullSizeContentView)
        w.styleMask.insert(.resizable)
        [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].forEach { w.standardWindowButton($0)?.isHidden = true }
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.isMovableByWindowBackground = true
        w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        w.minSize = NSSize(width: 150, height: 90)
        w.setFrameAutosaveName("HomeHubDesktopWidget")
        if w.frame.width < 150 { w.setContentSize(WidgetSize.medium.size) }
    }

    final class Coordinator {
        private var token: NSObjectProtocol?
        func observe(_ w: NSWindow) {
            token = NotificationCenter.default.addObserver(forName: .widgetResize, object: nil, queue: .main) { [weak w] note in
                guard let w, let s = note.object as? WidgetSize else { return }
                var f = w.frame
                let top = f.maxY
                f.size = s.size
                f.origin.y = top - f.size.height   // верхний край остаётся на месте
                w.setFrame(f, display: true, animate: true)
            }
        }
        deinit { if let t = token { NotificationCenter.default.removeObserver(t) } }
    }
}

/// Цвета плашки как у Apple (те же, что в виджете iPhone).
func chipColors(_ hex: String?, dark: Bool, strong: Bool) -> (text: Color, fill: Color, bar: Color) {
    var r = 0.56, g = 0.56, b = 0.58
    if let h = hex?.trimmingCharacters(in: CharacterSet(charactersIn: "#")), h.count == 6, let v = UInt32(h, radix: 16) {
        r = Double((v >> 16) & 255) / 255; g = Double((v >> 8) & 255) / 255; b = Double(v & 255) / 255
    }
    let target = dark ? 1.0 : 0.0
    let k = dark ? 0.32 : 0.30
    let text = Color(red: r + (target - r) * k, green: g + (target - g) * k, blue: b + (target - b) * k)
    let base = Color(red: r, green: g, blue: b)
    return (text, base.opacity(dark ? (strong ? 0.34 : 0.22) : (strong ? 0.26 : 0.17)), base)
}

func dayNumber(_ d: Date) -> String { String(Calendar.current.component(.day, from: d)) }

/// «СЕГОДНЯ», «ЗАВТРА» или день недели.
func columnTitle(_ d: Date, today: Date) -> String {
    let cal = Calendar.current
    if cal.isDate(d, inSameDayAs: today) { return "СЕГОДНЯ" }
    if let t = cal.date(byAdding: .day, value: 1, to: today), cal.isDate(d, inSameDayAs: t) { return "ЗАВТРА" }
    let f = DateFormatter(); f.locale = Locale(identifier: "ru_RU"); f.dateFormat = "EEEE"
    return f.string(from: d).uppercased()
}
