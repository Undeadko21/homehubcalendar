import SwiftUI
import WebKit
import UIKit

/// Веб-интерфейс календаря (тот же, что в браузере и в приложении для Android).
struct WebView: UIViewRepresentable {
    let url: URL
    let reloadToken: Int
    let hiddenCalendars: Set<String>?
    @Binding var locked: Bool
    let onHiddenCalendars: (Set<String>) -> Void

    private static let calendarHandler = "homeHubHiddenCalendars"

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Метка приложения в User-Agent: сервер показывает версию на странице «Устройства».
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        config.applicationNameForUserAgent = "HomeHubApp/\(version) (iPhone)"
        config.userContentController.add(context.coordinator, name: Self.calendarHandler)
        applyCalendarScript(config.userContentController)
        context.coordinator.locked = $locked
        context.coordinator.hiddenCalendars = hiddenCalendars
        context.coordinator.onHiddenCalendars = onHiddenCalendars
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        let refresh = UIRefreshControl()
        refresh.addTarget(context.coordinator, action: #selector(Coordinator.pulled(_:)), for: .valueChanged)
        web.scrollView.refreshControl = refresh
        context.coordinator.web = web
        context.coordinator.baseURL = url
        context.coordinator.lastToken = reloadToken
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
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
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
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
        var locked: Binding<Bool>?
        var onHiddenCalendars: ((Set<String>) -> Void)?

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
                  let expected = origin(baseURL), let actual = origin(message.frameInfo.request.url) else { return }
            let upgraded = expected.scheme == "http" && expected.port == 80
                && actual.scheme == "https" && actual.port == 443 && actual.host == expected.host
            guard actual == expected || upgraded else { return }
            if let keys = message.body as? [String] { onHiddenCalendars?(Set(keys)) }
            if let flag = (message.body as? [String: Bool])?["locked"] { locked?.wrappedValue = flag }
        }
        weak var web: WKWebView?

        @objc func pulled(_ sender: UIRefreshControl) {
            web?.reload()
            sender.endRefreshing()
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // Внешние ссылки открываем в браузере, а не внутри календаря.
            if navigationAction.navigationType == .linkActivated, let u = navigationAction.request.url,
               let host = u.host, host != baseURL?.host, ["http", "https"].contains(u.scheme ?? "") {
                UIApplication.shared.open(u)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
