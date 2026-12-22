import SwiftUI
import WebKit
import AppKit

/// Веб-интерфейс календаря (тот же, что в браузере и в приложении для Android).
struct WebView: NSViewRepresentable {
    let url: URL
    let reloadToken: Int
    let hiddenCalendars: Set<String>?
    let quickEvent: AppModel.QuickEventRequest?
    let onQuickResult: (UUID, String?) -> Void
    let onHiddenCalendars: (Set<String>) -> Void

    private static let calendarHandler = "homeHubHiddenCalendars"

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Метка приложения в User-Agent: сервер показывает версию на странице «Устройства».
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        config.applicationNameForUserAgent = "HomeHubApp/\(version) (Mac)"
        config.userContentController.add(context.coordinator, name: Self.calendarHandler)
        applyCalendarScript(config.userContentController)
        context.coordinator.hiddenCalendars = hiddenCalendars
        context.coordinator.onHiddenCalendars = onHiddenCalendars
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        context.coordinator.baseURL = url
        context.coordinator.lastToken = reloadToken
        web.load(URLRequest(url: url))
        context.coordinator.apply(quickEvent, to: web, completion: onQuickResult)
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        let c = context.coordinator
        c.onHiddenCalendars = onHiddenCalendars
        if c.baseURL != url || c.hiddenCalendars != hiddenCalendars {
            applyCalendarScript(web.configuration.userContentController)
            c.hiddenCalendars = hiddenCalendars
        }
        if c.baseURL != url {
            c.baseURL = url
            web.load(URLRequest(url: url))
        } else if c.lastToken != reloadToken {
            c.lastToken = reloadToken
            web.reload()
        }
        c.apply(quickEvent, to: web, completion: onQuickResult)
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.delivery?.cancel()
        web.configuration.userContentController.removeScriptMessageHandler(forName: calendarHandler)
    }

    private func applyCalendarScript(_ controller: WKUserContentController) {
        controller.removeAllUserScripts()
        guard let hiddenCalendars else { return }
        let values = [url.absoluteString] + hiddenCalendars.sorted()
        guard let data = try? JSONEncoder().encode(values),
              let json = String(data: data, encoding: .utf8) else { return }
        let source = """
            (() => {
                const [url, ...keys] = \(json);
                const base = new URL(url);
                const upgraded = base.protocol === "http:" && !base.port
                    && location.protocol === "https:" && !location.port && location.hostname === base.hostname;
                if (location.origin === base.origin || upgraded) window.HomeHubIPhoneHiddenCalendars = keys;
            })();
            """
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var baseURL: URL?
        var lastToken = 0
        var hiddenCalendars: Set<String>?
        var onHiddenCalendars: ((Set<String>) -> Void)?

        var delivery: Task<Void, Never>?
        private var lastRequest: UUID?

        @MainActor
        func apply(_ request: AppModel.QuickEventRequest?, to web: WKWebView,
                   completion: @escaping (UUID, String?) -> Void) {
            guard lastRequest != request?.id else { return }
            delivery?.cancel()
            lastRequest = request?.id
            guard let request, let expected = origin(baseURL), let base = expected.url else { return }
            // Передаём только выбранный день без времени. Повторно проверяем origin в момент выполнения.
            let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: request.date)
            guard let year = parts.year, let month = parts.month, let day = parts.day else { return }
            let script = """
                const url = new URL(base);
                const upgraded = url.protocol === "http:" && !url.port &&
                    location.protocol === "https:" && !location.port && location.hostname === url.hostname;
                if (url.origin !== location.origin && !upgraded) return "blocked";
                return window.homeHubQuickEvent?.(year, month, day) ?? "loading";
                """
            delivery = Task { @MainActor [weak web] in
                for _ in 0..<40 {
                    guard !Task.isCancelled, let web else { return }
                    if !web.isLoading, web.url != nil {
                        guard let actual = self.origin(web.url), actual == expected ||
                            (expected.scheme == "http" && expected.port == 80 && actual.scheme == "https"
                                && actual.port == 443 && actual.host == expected.host) else {
                            completion(request.id, "Откройте главную страницу календаря.")
                            return
                        }
                        web.window?.makeFirstResponder(web)
                        let result: String? = await withCheckedContinuation { continuation in
                            web.callAsyncJavaScript(script, arguments: [
                                "base": base.absoluteString, "year": year, "month": month, "day": day
                            ], in: nil, in: .page) { response in
                                continuation.resume(returning: (try? response.get()) as? String)
                            }
                        }
                        guard !Task.isCancelled else { return }
                        if let result, result != "loading" {
                            let messages = ["draft": "Завершите текущую форму перед созданием события.",
                                            "login": "Войдите в календарь и повторите ввод.",
                                            "readonly": "Нет доступных календарей для записи."]
                            completion(request.id, result == "opened" ? nil :
                                (messages[result] ?? "Откройте главную страницу календаря."))
                            return
                        }
                    }
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
                completion(request.id, "Не удалось открыть форму. Проверьте подключение и обновите календарь.")
            }
        }

        private func origin(_ url: URL?) -> URLComponents? {
            guard let url, let scheme = url.scheme, let host = url.host,
                  scheme == "http" || scheme == "https" else { return nil }
            var components = URLComponents()
            components.scheme = scheme
            components.host = host.lowercased()
            components.port = url.port ?? (scheme == "https" ? 443 : 80)
            return components
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == WebView.calendarHandler, message.frameInfo.isMainFrame,
                  let expected = origin(baseURL), let actual = origin(message.frameInfo.request.url),
                  let keys = message.body as? [String] else { return }
            let upgraded = expected.scheme == "http" && expected.port == 80
                && actual.scheme == "https" && actual.port == 443 && actual.host == expected.host
            if actual == expected || upgraded { onHiddenCalendars?(Set(keys)) }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // Внешние ссылки открываем в браузере, а не внутри календаря.
            if navigationAction.navigationType == .linkActivated, let u = navigationAction.request.url,
               let host = u.host, host != baseURL?.host, ["http", "https"].contains(u.scheme ?? "") {
                NSWorkspace.shared.open(u)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
