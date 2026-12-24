import SwiftUI
import UIKit
import BackgroundTasks
import UserNotifications

let refreshTaskID = "ru.homehub.calendar.refresh"

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        if UserDefaults.standard.object(forKey: "notify") as? Bool ?? true { Notifier.requestAuthorization() }
        return true
    }

    // Уведомления показываем и когда приложение открыто.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    // Кнопки «Отвезу я / Не могу» в уведомлении о поездке.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        Notifier.handle(response, done: completionHandler)
    }
}

func scheduleBackgroundRefresh() {
    let req = BGAppRefreshTaskRequest(identifier: refreshTaskID)
    req.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
    try? BGTaskScheduler.shared.submit(req)
}

@main
struct HomeHubApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var live = LiveController()
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .environmentObject(live)
                .task(id: LiveTrigger(now: model.now, updated: model.lastUpdate, revision: model.revision,
                                      hidden: model.hiddenCalendars, options: live.options, locked: live.locked, phase: phase)) {
                    await live.sync(model, foreground: phase == .active)
                }
        }
        .onChange(of: phase) { newPhase in
            if newPhase == .active {
                Task { await model.refresh() }
                Signing.scheduleReminder()
            } else if newPhase == .background {
                scheduleBackgroundRefresh()
            }
        }
        // iOS сам решает, когда запускать фоновое обновление: обычно раз в несколько часов.
        .backgroundTask(.appRefresh(refreshTaskID)) {
            scheduleBackgroundRefresh()
            await model.refresh()
            await live.sync(model, foreground: false)
        }
    }
}

private struct LiveTrigger: Equatable {
    let now: Date
    let updated: Date?
    let revision: Int
    let hidden: Set<String>?
    let options: LiveOptions
    let locked: Bool
    let phase: ScenePhase
}
