import AppIntents
import Foundation
import HomeHubCore

struct CalendarStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "Проверить домашний календарь"
    static var description = IntentDescription("Время обновления и число событий за сегодня для выбранного профиля.")
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let model = AppModel.shared
        let answer: String
        if model.configured {
            answer = VoiceStatus.response(snapshot: model.snapshot, personID: model.siriPerson,
                                          hidden: model.hiddenCalendars ?? [], saved: model.source == .cache,
                                          now: Date())
        } else {
            answer = "Подключите Домашний календарь в настройках приложения."
        }
        return .result(value: answer, dialog: "\(answer)")
    }
}

struct CalendarShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CalendarStatusIntent(), phrases: [
            "Проверь \(.applicationName)",
            "Покажи статус приложения \(.applicationName)"
        ], shortTitle: "Проверить календарь", systemImageName: "calendar")
    }
}
