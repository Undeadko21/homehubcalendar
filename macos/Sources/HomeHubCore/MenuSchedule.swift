import Foundation

/// Описание приглашения не попадает в снимок или в кэш приложения.
public struct MenuEvent: Decodable {
    public let event: Event
    public let meeting: URL?

    private enum Keys: String, CodingKey { case url, description }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        event = try Event(from: decoder)
        let url = try c.decodeIfPresent(String.self, forKey: .url)
        let text = try c.decodeIfPresent(String.self, forKey: .description)
        meeting = Self.meetingURL(in: [url, event.location, text].compactMap { $0 }.joined(separator: "\n"))
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    public static func meetingURL(in text: String) -> URL? {
        let links = detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
        for match in links {
            guard let url = match.url, url.scheme?.lowercased() == "https",
                  url.user == nil, url.password == nil, url.port == nil || url.port == 443,
                  let host = url.host?.lowercased(), !url.path.isEmpty, url.path != "/" else { continue }
            let domains = ["meet.google.com", "teams.microsoft.com", "teams.live.com", "teams.cloud.microsoft",
                           "telemost.yandex.ru", "telemost.yandex.com", "meet.jit.si", "zoom.us", "webex.com",
                           "calls.vk.com", "trueconf.ru"]
            if domains.contains(host) || host.hasSuffix(".zoom.us") || host.hasSuffix(".webex.com")
                || host == "talk.kontur.ru" { return url }
        }
        return nil
    }
}
