import SeriesShared
import Foundation
import UIKit
import UserNotifications
import WatashiCore

/// 端末の通知と振動。安全に関わる通知（逸脱）と任意の通知（分岐接近）を区別する
@MainActor
final class NotificationService: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published private(set) var authorized: Bool?

    override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
        Task { await refresh() }
    }

    func refresh() async {
        let s = await UNUserNotificationCenter.current().notificationSettings()
        authorized = s.authorizationStatus == .authorized || s.authorizationStatus == .provisional
    }

    func requestPermission() async {
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            SeriesLog.event("notify.auth", ["granted": .bool(granted)])
        } catch { SeriesLog.error("notify.auth", error) }
        await refresh()
    }

    func post(_ alert: HikeAlert, settings: AppSettings) {
        switch alert {
        case .offRoute, .backOnRoute, .signalLost:
            guard settings.deviationNotifications else { return }
        case .approachingJunction:
            guard settings.junctionNotifications else { return }
        case .lastServiceRisk, .daylightRisk:
            break
        }
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = .default
        if case .offRoute = alert { content.interruptionLevel = .timeSensitive }
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
        haptic(for: alert)
    }

    private func haptic(for alert: HikeAlert) {
        let g = UINotificationFeedbackGenerator()
        switch alert {
        case .offRoute, .lastServiceRisk, .daylightRisk, .signalLost: g.notificationOccurred(.warning)
        case .approachingJunction: g.notificationOccurred(.success)
        case .backOnRoute: break
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }
}

/// 本人専用の固定的な設定。置くのはLLMとコース逸脱・分岐の通知のみ
struct AppSettings: Codable, Equatable {
    var deviationNotifications = true
    var junctionNotifications = true

    static let key = "appSettings.v1"
    static func load() -> AppSettings {
        guard let d = UserDefaults.standard.data(forKey: key), let s = try? JSONDecoder().decode(AppSettings.self, from: d) else { return AppSettings() }
        return s
    }
    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) }
    }
}
