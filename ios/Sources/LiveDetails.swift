import SwiftUI
import WebKit

private final class MeetingSession: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Ссылки на видеовстречи получаем только в открытом приложении, не передаём в ActivityKit.
struct LiveDetails: View {
    @ObservedObject var model: AppModel
    let row: LiveEntry
    @Environment(\.dismiss) private var dismiss
    @State private var meeting: URL?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(row.title).font(.title2.bold())
                    Text(row.begin.formatted(date: .abbreviated, time: .shortened) + " – " +
                         row.end.formatted(date: .omitted, time: .shortened))
                    if !row.names.isEmpty { Text(row.names) }
                    if row.conflict { Label("Есть пересечение", systemImage: "exclamationmark.triangle") }
                }
                if let route = row.maps {
                    Link(destination: route) { Label("Маршрут", systemImage: "location") }
                } else if !row.location.isEmpty { Text(row.location) }
                if let meeting {
                    Link(destination: meeting) { Label("Присоединиться в Teams", systemImage: "video") }
                }
            }
            .navigationTitle(row.trip ? "Поездка" : "Событие")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Готово") { dismiss() } }
        }
        .task(id: row.id) { await findMeeting() }
    }

    private func findMeeting() async {
        guard !row.trip, let base = model.webBase,
              var url = URLComponents(url: base.appendingPathComponent("api/events"), resolvingAgainstBaseURL: false) else { return }
        let iso = ISO8601DateFormatter()
        url.queryItems = [URLQueryItem(name: "start", value: iso.string(from: row.begin)),
                          URLQueryItem(name: "end", value: iso.string(from: row.end))]
        let cookies: [HTTPCookie] = await withCheckedContinuation { cont in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cont.resume(returning: $0) }
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.httpCookieStorage?.setCookies(cookies.filter { $0.name == "homecal_auth" }, for: base, mainDocumentURL: base)
        let session = URLSession(configuration: config, delegate: MeetingSession(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        guard !Task.isCancelled, model.webBase == base, let address = url.url,
              let (data, response) = try? await session.data(from: address),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let event = list.first(where: { $0["id"] as? String == row.eventID }),
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return }
        let text = ["url", "location", "description"].compactMap { event[$0] as? String }.joined(separator: " ")
        meeting = detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap(\.url).first {
            $0.scheme == "https" && ["teams.microsoft.com", "teams.live.com", "teams.cloud.microsoft"].contains($0.host?.lowercased() ?? "")
        }
    }
}
