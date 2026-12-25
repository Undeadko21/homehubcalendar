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
    #if os(macOS)
    static let shared = AppModel()
    @Published var siriPerson: String {
        didSet { defaults.set(siriPerson, forKey: "siriPerson") }
    }
    #endif
    enum Source { case none, server, cloud, cache }

    private let defaults = UserDefaults.standard

    @Published var serverURL: String { didSet { if oldValue != serverURL { resetConnection() }; defaults.set(serverURL, forKey: "serverURL") } }
    @Published var code: String { didSet { if oldValue != code { resetConnection() }; defaults.set(code, forKey: "cloudCode") } }
    @Published var menuPeople: Set<String> { didSet { defaults.set(Array(menuPeople), forKey: "menuPeople") } }
    @Published var tripPeople: Set<String> { didSet { defaults.set(Array(tripPeople), forKey: "tripPeople"); reschedule() } }
    @Published var notify: Bool { didSet { defaults.set(notify, forKey: "notify"); if notify { Notifier.requestAuthorization() }; reschedule() } }
    @Published var lead: Int { didSet { defaults.set(lead, forKey: "lead"); reschedule() } }

    @Published var hiddenCalendars: Set<String>? {
        didSet { defaults.set(hiddenCalendars?.sorted(), forKey: "hiddenCalendars") }
    }

    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var source: Source = .none
    @Published private(set) var lastUpdate: Date?
    @Published private(set) var error: String?
    @Published private(set) var now = Date()
    @Published private(set) var webOK = false {
        didSet {
            #if os(macOS)
            if !webOK { quickEvent = nil }
            #endif
        }
    }
    @Published var reloadToken = 0

    #if os(macOS)
    struct QuickEventRequest: Identifiable {
        let id = UUID()
        let date: Date
    }

    @Published var quickEvent: QuickEventRequest?
    @Published var quickEventError: String?

    func requestQuickEvent(on date: Date) {
        guard configured, webOK, webBase != nil else {
            quickEventError = "Для создания события подключитесь к серверу календаря."
            return
        }
        quickEventError = nil
        quickEvent = QuickEventRequest(date: date)
    }
    #endif

    @Published private(set) var changes: [OfflineChange] = []
    @Published private(set) var sending: UUID?
    @Published private(set) var syncMessage: String?
    private var queueReadable = true
    private var failures = 0
    private var busy = false

    init() {
        #if os(macOS)
        siriPerson = defaults.string(forKey: "siriPerson") ?? ""
        #endif
        serverURL = defaults.string(forKey: "serverURL") ?? ""
        code = defaults.string(forKey: "cloudCode") ?? ""
        hiddenCalendars = defaults.stringArray(forKey: "hiddenCalendars").map { Set($0) }
        menuPeople = Set(defaults.stringArray(forKey: "menuPeople") ?? [])
        tripPeople = Set(defaults.stringArray(forKey: "tripPeople") ?? [])
        notify = defaults.object(forKey: "notify") as? Bool ?? true
        lead = defaults.object(forKey: "lead") as? Int ?? 30
        if let data = try? Data(contentsOf: Self.cacheURL), let snap = try? Snapshot.decode(data) {
            snapshot = snap
            lastUpdate = DateParse.parse(snap.generated)
            source = .cache
        }
        readChanges()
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

    var webBase: URL? { Cloud.parse(code)?.primaryServer ?? serverBase }

    var configured: Bool { serverBase != nil || Cloud.parse(code) != nil }
    var people: [Person] { snapshot?.people ?? [] }

    var visibleEvents: [Event] {
        let hidden = hiddenCalendars ?? []
        return (snapshot?.events ?? []).filter { $0.isVisible(hiding: hidden) }
    }

    var upcoming: [AgendaItem] {
        Agenda.upcoming(visibleEvents, people: menuPeople, now: now)
    }

    var menuTitle: String { Agenda.menuTitle(upcoming.first, now: now) }

    var statusText: String {
        let t = lastUpdate.map { Self.time.string(from: $0) } ?? ""
        switch source {
        case .server: return "Сервер · " + t
        case .cloud: return "Через облако · \(t)"
        case .cache: return (error == nil ? "Сохранено" : "Нет связи") + (lastUpdate.map { " · " + $0.formatted(date: .numeric, time: .shortened) } ?? "")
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

    private(set) var revision = 0
    private var pendingRefresh: Task<Void, Never>?

    private func resetConnection() {
        #if os(macOS)
        siriPerson = ""
        #endif
        revision += 1
        readChanges()
        // Явное пустое множество приоритетнее старого localStorage в WebView.
        hiddenCalendars = []
        Notifier.resetConnection()
        snapshot = nil
        lastUpdate = nil
        source = .none
        error = nil
        failures = 0
        webOK = false
        try? FileManager.default.removeItem(at: Self.cacheURL)
        pendingRefresh?.cancel()
        pendingRefresh = Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            await refresh()
        }
    }

    func refresh() async {
        guard !busy else { return }
        busy = true
        let request = revision
        defer {
            busy = false
            if request != revision { Task { await refresh() } }
        }
        now = Date()
        var problems: [String] = []
        let connection = Cloud.parse(code)
        if let base = webBase {
            do {
                let data: Data
                if let connection, connection.primaryServer == base, connection.widgetToken != nil {
                    do {
                        data = try await Cloud.fetchPublic(connection)
                    } catch CloudError.badResponse(401) {
                        data = try await fetchServer(base)
                    }
                } else {
                    data = try await fetchServer(base)
                }
                guard request == revision else { return }
                try accept(data, from: .server)
                failures = 0
                webOK = true
                if await sendChanges(base, request: request), revision == request {
                    // Получим новый снимок даже если очередь успела опустеть.
                    Task { await refresh() }
                }
                return
            } catch {
                guard request == revision else { return }
                if case AppError.pin = error {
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
        if let c = connection {
            do {
                let plain = try await Cloud.fetch(c)
                guard request == revision else { return }
                try accept(plain, from: .cloud)
                self.error = nil
                return
            } catch {
                problems.append("Облако: \(describe(error))")
            }
        }
        guard request == revision else { return }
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
        lastUpdate = DateParse.parse(snap.generated) ?? Date()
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

private final class OfflineSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

extension AppModel {
    private var journal: OfflineJournal {
        OfflineJournal(folder: Self.cacheURL.deletingLastPathComponent(), server: webBase?.absoluteString ?? serverURL,
                       connection: Cloud.parse(code)?.key ?? code)
    }

    private func readChanges() {
        changes = []
        sending = nil
        syncMessage = nil
        do {
            changes = try journal.read()
            queueReadable = true
        } catch {
            queueReadable = false
            syncMessage = "Не удалось прочитать очередь. Изменения на диске сохранены."
        }
    }

    private func saveChanges(_ updated: [OfflineChange]) throws {
        guard queueReadable else { throw CocoaError(.fileReadCorruptFile) }
        try journal.write(updated)
        changes = updated
    }

    func enqueue(_ command: OfflineCommand, replacing id: UUID?) throws {
        guard command.offline_scope == snapshot?.offlineScope,
              !changes.contains(where: { $0.blocks(uid: command.uid, calendar: command.calendar) }) else {
            throw AppError.http(409)
        }
        try saveChanges(changes.filter { $0.id != id } + [OfflineChange(command)])
        syncMessage = "Сохранено на устройстве"
        Task { await refresh() }
    }

    func discard(_ id: UUID) {
        guard sending != id, let change = changes.first(where: { $0.id == id }),
              change.acceptedUID == nil || change.conflict != nil else { return }
        do {
            try saveChanges(changes.filter { $0.id != id })
            syncMessage = "Убрано из очереди"
        } catch { syncMessage = "Не удалось обновить очередь" }
    }

    private func sendChanges(_ base: URL, request: Int) async -> Bool {
        guard let scope = snapshot?.offlineScope, !scope.isEmpty, queueReadable else { return false }
        let cookies: [HTTPCookie] = await withCheckedContinuation { cont in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cont.resume(returning: $0) }
        }
        guard request == revision else { return false }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.httpCookieStorage?.setCookies(cookies.filter { $0.name == "homecal_auth" }, for: base, mainDocumentURL: base)
        let session = URLSession(configuration: config, delegate: OfflineSessionDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        #if os(macOS)
        let device = "Macintosh"
        #else
        let device = "iPhone"
        #endif
        func post(_ path: String, data: Data) async throws -> (Data, Int) {
            var req = URLRequest(url: base.appendingPathComponent(path))
            req.setValue("HomeHubApp/\(version) (\(device))", forHTTPHeaderField: "User-Agent")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpMethod = "POST"
            req.httpBody = data
            let (body, response) = try await session.data(for: req)
            return (body, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }

        var accepted = false
        for change in changes where change.conflict == nil {
            guard request == revision, !Task.isCancelled else { return false }
            guard let index = changes.firstIndex(where: { $0.id == change.id }) else { continue }
            do {
                guard change.command.offline_scope == scope else {
                    var updated = changes
                    updated[index].conflict = "Подключён другой сервер. Изменение не отправлено."
                    try saveChanges(updated)
                    continue
                }
                sending = change.id
                defer { if sending == change.id { sending = nil } }
                let (body, status) = try await post("api/offline/event", data: JSONEncoder().encode(change.command))
                guard request == revision, let position = changes.firstIndex(where: { $0.id == change.id }) else { return false }
                let response = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
                if status == 200, response?["ok"] as? Bool == true,
                   let pending = response?["pending"] as? Bool, let uid = response?["uid"] as? String, !uid.isEmpty {
                    if pending {
                        if change.acceptedUID == nil {
                            var updated = changes
                            updated[position].acceptedUID = uid
                            try saveChanges(updated)
                            syncMessage = "Принято сервером"
                            accepted = true
                        }
                    } else {
                        try saveChanges(changes.filter { $0.id != change.id })
                        syncMessage = "Отправлено в календарь"
                        accepted = true
                    }
                } else if status == 409 || status == 422 || status == 400 || status == 403 {
                    var updated = changes
                    let message = (response?["detail"] as? [String: Any])?["message"]
                    updated[position].conflict = message as? String ?? "Изменение не принято. Проверьте данные и доступ."
                    try saveChanges(updated)
                } else {
                    syncMessage = status == 401 ? "Войдите в календарь для отправки" : "Сервер не подтвердил изменения. Повторим позже."
                    break
                }
            } catch {
                if request == revision { syncMessage = "Очередь сохранена. Повторим позже." }
                break
            }
        }
        guard request == revision, !Task.isCancelled else { return false }
        let conflicts = changes.filter { $0.conflict != nil }.count
        let info: [String: Any] = ["pending": changes.count - conflicts, "conflicts": conflicts,
                                   "synced_at": ISO8601DateFormatter().string(from: Date())]
        if let data = try? JSONSerialization.data(withJSONObject: info) {
            _ = try? await post("api/devices/sync", data: data)
        }
        return accepted
    }
}
