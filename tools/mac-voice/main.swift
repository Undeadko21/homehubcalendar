import AppKit

// Запускается действием «Открыть приложение». Нет сети и доступа к командам записи.
let preferences = UserDefaults(suiteName: "ru.homehub.calendar.mac")
let person = preferences?.string(forKey: "siriPerson") ?? ""
let hidden = Set(preferences?.stringArray(forKey: "hiddenCalendars") ?? [])
let cache = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
    .appendingPathComponent("HomeHubCalendar/snapshot.json")
let snapshot = cache.flatMap { try? Data(contentsOf: $0) }.flatMap { try? Snapshot.decode($0) }
let now = Date()
let answer = VoiceStatus.response(snapshot: snapshot, personID: person, hidden: hidden,
                                  saved: true, now: now)

if CommandLine.arguments.contains("--check") {
    // Не выводим профиль, время и число встреч в диагностике.
    guard let snapshot, snapshot.covers(now), !person.isEmpty,
          snapshot.people.contains(where: { $0.id == person }),
          answer.contains("Событий за сегодня") else {
        print("Проверьте профиль Siri и обновите календарь.")
        exit(1)
    }
    print("Сводка за сегодня готова.")
    exit(0)
}

// «Открыть приложение» ожидает уведомления о завершении запуска от AppKit.
final class VoiceDelegate: NSObject, NSApplicationDelegate {
    let speech = Process()
    var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 430, height: 128),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = "Семейная сводка"
        panel.isReleasedWhenClosed = false
        let label = NSTextField(wrappingLabelWithString: answer)
        label.frame = NSRect(x: 24, y: 16, width: 382, height: 96)
        label.font = .systemFont(ofSize: 18)
        panel.contentView?.addSubview(label)
        window = panel
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // stdin вместо аргумента процесса, чтобы ответ не оказался в списке процессов.
        let input = Pipe()
        speech.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        speech.arguments = ["-v", "Milena"]
        speech.standardInput = input
        speech.terminationHandler = { _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
        do {
            try speech.run()
            input.fileHandleForWriting.write(Data((answer + "\n").utf8))
            input.fileHandleForWriting.closeFile()
        } catch {
            NSApp.presentError(error)
            NSApp.terminate(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        if speech.isRunning { speech.terminate() }
    }
}

let delegate = VoiceDelegate()
let application = NSApplication.shared
application.delegate = delegate
application.run()
