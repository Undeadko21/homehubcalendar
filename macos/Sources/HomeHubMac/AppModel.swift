import Foundation
import SwiftUI
import WebKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif
#if canImport(HomeHubCore)
import HomeHubCore
#endif

enum AppError: LocalizedError {
    case pin, http(Int)
    var errorDescription: String? {
        switch self {
        case .pin: return "нужен PIN: войдите в окне календаря"
        case .http(let c): return "ответ \(c)"
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    enum Source { case none, server, cloud, cache }

    private let defaults = UserDefaults.standard

    @Published var serverURL: String { didSet { defaults.set(serverURL, forKey: "serverURL"); failures = 0; Task { await refresh() } } }
    @Published var code: String { didSet { defaults.set(code, forKey: "cloudCode"); Task { await refresh() } } }
    @Published var menuPeople: Set<String> { didSet { defaults.set(Array(menuPeople), forKey: "menuPeople") } }
    @Published var tripPeople: Set<String> { didSet { defaults.set(Array(tripPeople), forKey: "tripPeople"); reschedule() } }
    @Published var notify: Bool { didSet { defaults.set(notify, forKey: "notify"); if notify { Notifier.requestAuthorization() }; reschedule() } }
    @Published var lead: Int { didSet { defaults.set(lead, forKey: "lead"); reschedule() } }

    #if os(iOS)
    @Published var hiddenCalendars: Set<String>? {
        didSet { defaults.set(hiddenCalendars?.sorted(), forKey: "hiddenCalendars") }
    }
    #endif

    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var source: Source = .none
    @Published private(set) var lastUpdate: Date?
    @Published private(set) var error: String?
    @Published private(set) var now = Date()
    @Published private(set) var webOK = false
    @Published var reloadToken = 0

    private var failures = 0
    private var busy = false

    init() {
        serverURL = defaults.string(forKey: "serverURL") ?? ""
        code = defaults.string(forKey: "cloudCode") ?? ""
        #if os(iOS)
        hiddenCalendars = defaults.stringArray(forKey: "hiddenCalendars").map { Set($0) }
        #endif
        menuPeople = Set(defaults.stringArray(forKey: "menuPeople") ?? [])
        tripPeople = Set(defaults.stringArray(forKey: "tripPeople") ?? [])
        notify = defaults.object(forKey: "notify") as? Bool ?? true
        lead = defaults.object(forKey: "lead") as? Int ?? 30
        if let data = try? Data(contentsOf: Self.cacheURL), let snap = try? Snapshot.decode(data) {
            snapshot = snap
            source = .cache
        }
        start()
    }

    #if DEBUG
    /// Для снимков экрана в тестах: подставить готовый снимок и «текущее время».
    func loadPreview(_ snap: Snapshot, now: Date, people: Set<String> = []) {
        snapshot = snap; source = .server; self.now = now; menuPeople = people
    }
    #endif

    private func start() {
        Task { await loop() }
        #if os(macOS)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let model = self else { return }
            Task { @MainActor in await model.refresh() }
        }
        #endif
    }

    // MARK: - Состояние

    var serverBase: URL? {
        var s = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        if !s.contains("://") { s = "http://" + s }
        return URL(string: s)
    }

    /// Подключение по QR-коду: страница /connect открывает homehub://connect?c=hhc1.… Код тот же, что вставляется вручную,
    /// поэтому уже подключённым устройствам ничего делать не нужно. Если адреса сервера ещё нет — берём публичный из кода.
    @discardableResult
    func connect(url: URL) -> Bool {
        guard url.scheme == "homehub", url.host == "connect",
              let c = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "c" })?.value,
              let parsed = Cloud.parse(c) else { return false }
        if serverURL.trimmingCharacters(in: .whitespaces).isEmpty, let pub = parsed.publicURL { serverURL = pub }
        code = c
        return true
    }

    /// Сейчас данные идут через публичный адрес (дом недоступен).
    @Published var viaInternet = false

    /// Адрес для окна календаря: дома — домашний, вне дома — публичный из кода подключения.
    var webBase: URL? {
        if viaInternet, let s = Cloud.parse(code)?.publicURL, let u = URL(string: s) { return u }
        return serverBase
    }

    var configured: Bool { serverBase != nil || Cloud.parse(code) != nil }
    var people: [Person] { snapshot?.people ?? [] }

    var upcoming: [AgendaItem] {
        let events = snapshot?.events ?? []
        #if os(iOS)
        let hidden = hiddenCalendars ?? []
        let visible = events.filter { event in
            guard let calendars = event.calendars, !calendars.isEmpty else { return true }
            return calendars.contains { !hidden.contains($0) }
        }
        return Agenda.upcoming(visible, people: menuPeople, now: now)
        #else
        return Agenda.upcoming(events, people: menuPeople, now: now)
        #endif
    }

    var menuTitle: String { Agenda.menuTitle(upcoming.first, now: now) }

    var statusText: String {
        let t = lastUpdate.map { Self.time.string(from: $0) } ?? ""
        switch source {
        case .server: return (viaInternet ? "Через интернет · " : "Сервер дома · ") + t
        case .cloud: return "Через облако · \(t)"
        case .cache: return "Нет связи, показан последний снимок"
        case .none: return configured ? "Загружаю…" : "Не подключено"
        }
    }

    static let time: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "HH:mm"
        return f
    }()

    // MARK: - Обновление

    private func loop() async {
        var tick = 0
        while !Task.isCancelled {
            if tick % 2 == 0 { await refresh() } else { now = Date() }
            tick += 1
            try? await Task.sleep(nanoseconds: 30_000_000_000)
        }
    }

    func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        now = Date()
        var problems: [String] = []
        if let base = serverBase {
            do {
                let data = try await fetchServer(base)
                try accept(data, from: .server)
                viaInternet = false
                failures = 0
                webOK = true
                return
            } catch {
                if case AppError.pin = error {
                    // Сервер отвечает, но нужен вход: показываем окно календаря, чтобы человек мог ввести пароль.
                    failures = 0
                    webOK = true
                } else {
                    failures += 1
                    if failures >= 2 { webOK = false }
                }
                problems.append("Сервер: \(describe(error))")
            }
        } else {
            webOK = false
        }
        if let c = Cloud.parse(code) {
            if c.publicURL != nil, c.widgetToken != nil {
                do {
                    let data = try await Cloud.fetchPublic(c)
                    try accept(data, from: .server)
                    viaInternet = true
                    webOK = true
                    self.error = nil
                    return
                } catch {
                    problems.append("Интернет: \(describe(error))")
                }
            }
            do {
                let plain = try await Cloud.fetch(c)
                try accept(plain, from: .cloud)
                self.error = nil
                return
            } catch {
                problems.append("Облако: \(describe(error))")
            }
        }
        self.error = problems.isEmpty ? nil : problems.joined(separator: "\n")
        if snapshot != nil { source = .cache }
    }

    private func fetchServer(_ base: URL) async throws -> Data {
        var req = URLRequest(url: base.appendingPathComponent("api/snapshot"))
        req.timeoutInterval = 3
        var (data, resp) = try await URLSession.shared.data(for: req)
        if (resp as? HTTPURLResponse)?.statusCode == 401 {
            await copyWebCookies()  // вход по PIN сделан в окне календаря — переносим куки
            (data, resp) = try await URLSession.shared.data(for: req)
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw AppError.pin }
        guard code == 200 else { throw AppError.http(code) }
        return data
    }

    private func copyWebCookies() async {
        let cookies: [HTTPCookie] = await withCheckedContinuation { cont in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cont.resume(returning: $0) }
        }
        for c in cookies { HTTPCookieStorage.shared.setCookie(c) }
    }

    private func accept(_ data: Data, from s: Source) throws {
        let snap = try Snapshot.decode(data)
        snapshot = snap
        source = s
        lastUpdate = Date()
        error = nil
        try? FileManager.default.createDirectory(at: Self.cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: Self.cacheURL, options: .atomic)
        reschedule()
    }

    private func reschedule() {
        guard let snap = snapshot else { return }
        Notifier.schedule(snap, enabled: notify, tripPeople: tripPeople, lead: lead)
    }

    private func describe(_ error: Error) -> String {
        if let e = error as? URLError {
            switch e.code {
            case .timedOut: return "не отвечает"
            case .cannotConnectToHost, .cannotFindHost, .notConnectedToInternet, .networkConnectionLost: return "нет связи"
            default: break
            }
        }
        return error.localizedDescription
    }

    static var cacheURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("HomeHubCalendar/snapshot.json")
    }
}
