import ActivityKit
import Foundation

@available(iOS 17.0, *)
struct CalendarActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let title: String
        let people: String
        let begin: Date
        let end: Date
        let trip: Bool
        let conflict: Bool
        let route: URL?
        let underway: Bool
    }
    let key: String
    let planned: Date
    var link: URL? { URL(string: "homehub://live/" + key) }
}
