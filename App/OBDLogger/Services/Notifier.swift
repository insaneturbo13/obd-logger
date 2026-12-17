import Foundation
import UserNotifications

/// Local notifications for watch points (coolant) and the unplug reminder, so they reach the
/// lock screen and a paired Watch even when the app isn't in front.
enum Notifier {
    static let unplugID = "unplug"
    private static let presenter = Presenter()

    /// Call while the app launches, so notifications that arrive with the app in front are handled.
    static func activate() { UNUserNotificationCenter.current().delegate = presenter }

    static func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(id: String, title: String, body: String, level: UNNotificationInterruptionLevel = .active) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.interruptionLevel = level
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// iOS drops a notification that arrives while its app is in front unless the app asks for
    /// it. The unplug reminder is asked for: the dashboard is usually open when the engine stops.
    /// The coolant alert isn't, since the dashboard already shows it.
    private final class Presenter: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
            completionHandler(notification.request.identifier == Notifier.unplugID ? [.banner, .list, .sound] : [])
        }
    }
}
