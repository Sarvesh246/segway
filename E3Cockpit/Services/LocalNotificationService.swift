import Foundation
import UserNotifications

enum LocalNotificationCategory: String, Sendable {
    case security = "e3cockpit.security"
    case safety = "e3cockpit.safety"
    case maintenance = "e3cockpit.maintenance"
    case chargeReminder = "e3cockpit.charge.tonight"
    case weather = "e3cockpit.weather"
}

protocol LocalNotificationPosting: Sendable {
    func postImmediate(id: String, title: String, body: String, category: LocalNotificationCategory, criticalSound: Bool) async
    func schedule(id: String, title: String, body: String, at date: Date, category: LocalNotificationCategory) async
}

struct DefaultLocalNotificationPoster: LocalNotificationPosting {
    static let shared = DefaultLocalNotificationPoster()

    func postImmediate(
        id: String,
        title: String,
        body: String,
        category: LocalNotificationCategory,
        criticalSound: Bool = false
    ) async {
        guard await ensureAuthorized() else { return }
        let content = makeContent(title: title, body: body, category: category, criticalSound: criticalSound)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }

    func schedule(
        id: String,
        title: String,
        body: String,
        at date: Date,
        category: LocalNotificationCategory
    ) async {
        guard date > Date(), await ensureAuthorized() else { return }
        let content = makeContent(title: title, body: body, category: category, criticalSound: false)
        let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        try? await UNUserNotificationCenter.current().add(request)
    }

    private func makeContent(
        title: String,
        body: String,
        category: LocalNotificationCategory,
        criticalSound: Bool
    ) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = category.rawValue
        content.sound = criticalSound ? .defaultCritical : .default
        content.interruptionLevel = criticalSound ? .timeSensitive : .active
        return content
    }

    private func ensureAuthorized() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        default:
            return false
        }
    }
}
