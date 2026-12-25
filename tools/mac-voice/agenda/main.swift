import SwiftUI
import AppKit

func loadSchedule() -> (Schedule, String)? {
    if CommandLine.arguments.contains("--demo") {
        let now = Date()
        let iso = ISO8601DateFormatter()
        iso.timeZone = .current
        let people = [Person(id: "1", name: "Анна", color: nil, emoji: nil)]
        let events = [Event(id: "demo", title: "Тестовое событие", start: iso.string(from: now),
                            end: iso.string(from: now.addingTimeInterval(600)), people: ["1"])]
        let snap = Snapshot(generated: iso.string(from: now), people: people, events: events)
        return (Schedule(snapshot: snap, hidden: [], calendar: .current, now: now), "1")
    }
    let defaults = UserDefaults(suiteName: "ru.homehub.calendar.mac")
    guard let id = defaults?.string(forKey: "siriPerson"), !id.isEmpty,
          let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
          let data = try? Data(contentsOf: folder.appendingPathComponent("HomeHubCalendar/snapshot.json")),
          let snap = try? Snapshot.decode(data), snap.people.contains(where: { $0.id == id })
    else { return nil }
    var schedule = Schedule(snapshot: snap, hidden: Set(defaults?.stringArray(forKey: "hiddenCalendars") ?? []),
                            calendar: .current, now: Date())
    schedule.birthdayFeed = try? JSONDecoder().decode(BirthdayFeed.self, from: data)
    return (schedule, id)
}

@MainActor
final class Reader: ObservableObject {
    @Published var output = Report(title: "Расписание", lines: [])
    @Published var people: [Person] = []
    @Published var selected = ""
    @Published var updated = ""
    @Published var speaking = false
    @Published var question = ""
    @Published var day = Date()
    private var voice: Process?

    func ask(_ text: String, on day: Date? = nil, silent: Bool = false) {
        stop()
        guard let (s, id) = loadSchedule() else {
            people = []
            updated = ""
            output = Report(title: "Обновите календарь и выберите профиль Siri.", lines: [])
            return
        }
        people = s.snapshot.people
        if !people.contains(where: { $0.id == selected }) { selected = id }
        let stamp = DateParse.parse(s.snapshot.generated)
        updated = stamp.map { "Снимок от " + s.date($0, "d MMMM, HH:mm") } ?? "Дата снимка неизвестна"
        output = s.reply(text, profile: selected, day: day)
        if !silent { read() }
    }

    func stop() {
        if let voice, voice.isRunning { voice.terminate() }
        voice = nil
        speaking = false
    }

    func read() {
        stop()
        let speech = Process()
        let input = Pipe()
        speech.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        speech.arguments = ["-v", "Milena"]
        speech.standardInput = input
        speech.terminationHandler = { [weak self] task in
            DispatchQueue.main.async {
                guard let self, self.voice === task else { return }
                self.voice = nil
                self.speaking = false
            }
        }
        do {
            try speech.run()
            voice = speech
            speaking = true
            let text = output.speech.replacingOccurrences(of: "[", with: " ").replacingOccurrences(of: "]", with: " ")
            input.fileHandleForWriting.write(Data((updated + ". " + text + "\n").utf8))
            input.fileHandleForWriting.closeFile()
        } catch { NSApp.presentError(error) }
    }
}

struct AgendaView: View {
    @ObservedObject var reader: Reader
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Picker("Профиль", selection: Binding(get: { reader.selected }, set: {
                    reader.selected = $0
                    reader.ask("сегодня", silent: true)
                })) {
                    if reader.people.isEmpty { Text("Не выбран").tag("") }
                    ForEach(reader.people) { Text($0.name).tag($0.id) }
                }.frame(width: 190)
                Spacer()
                DatePicker("Дата", selection: $reader.day, displayedComponents: .date).labelsHidden()
                Button("На дату") { reader.ask("", on: reader.day) }
            }
            HStack {
                TextField("Что завтра у Оли? Когда у Марка теннис?", text: $reader.question)
                    .focused($focused).onSubmit { reader.ask(reader.question) }
                Button("Спросить") { reader.ask(reader.question) }
            }.controlSize(.large)
            Text("Для голосового вопроса включите диктовку в строке и нажмите Return.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                ForEach(["Сегодня","Завтра","Сейчас","Ближайшая","Выходные"], id: \.self) { label in
                    Button(label) { reader.ask(label) }
                }
            }
            HStack {
                Button("Вся семья") { reader.ask("семья сегодня") }
                Button("Общие") { reader.ask("общие сегодня") }
                Button("Предварительные") { reader.ask("предварительные") }
                Button("Поездки") { reader.ask("поездки") }
                Button("Дни рождения") { reader.ask("дни рождения") }
            }
            Divider()
            Text(reader.output.title).font(.title2.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(reader.output.lines.indices, id: \.self) { index in
                        Text(reader.output.lines[index]).font(.body).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Divider()
                    }
                }
            }
            HStack {
                Text(reader.updated).foregroundStyle(.secondary)
                Spacer()
                Button(reader.speaking ? "Остановить" : "Прочитать") {
                    if reader.speaking { reader.stop() } else { reader.read() }
                }.buttonStyle(.borderedProminent)
            }
        }.padding(22).frame(minWidth: 620, minHeight: 470)
        .onAppear { focused = true }
    }
}

@MainActor
final class Delegate: NSObject, NSApplicationDelegate {
    let reader = Reader()
    var window: NSWindow?
    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let main = NSMenu()
        menu.addItem(withTitle: "Расписание", action: nil, keyEquivalent: "").submenu = main
        main.addItem(withTitle: "Завершить", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "Правка")
        menu.addItem(withTitle: "Правка", action: nil, keyEquivalent: "").submenu = edit
        for (label, action, key) in [("Вырезать","cut:","x"), ("Скопировать","copy:","c"),
                                     ("Вставить","paste:","v"), ("Выбрать всё","selectAll:","a")] {
            edit.addItem(withTitle: label, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        NSApp.mainMenu = menu
        reader.ask("", silent: true)
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 525),
                             styleMask: [.titled,.closable,.resizable,.miniaturizable], backing: .buffered, defer: false)
        panel.title = "Моё расписание"
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: AgendaView(reader: reader).environment(\.locale, Locale(identifier: "ru_RU")))
        window = panel
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if !CommandLine.arguments.contains("--silent") { reader.read() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window?.makeKeyAndOrderFront(nil)
        reader.selected = loadSchedule()?.1 ?? ""
        reader.ask("")
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { reader.stop() }
}

if CommandLine.arguments.contains("--check") {
    guard let (s, profile) = loadSchedule(), s.snapshot.covers(s.now) else { exit(1) }
    for q in ["сегодня","завтра","сейчас","ближайшая","семья","поездки","дни рождения","предварительные","выходные"] {
        guard !s.reply(q, profile: profile).speech.isEmpty else { exit(2) }
    }
    print("9 запросов обработаны. Данные не выводились.")
    exit(0)
}
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = Delegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
