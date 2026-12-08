// macOS notification when a background session finishes its turn and waits for you.
// Notifications need a bundled app (Claude Desk.app); a bare debug binary skips them.
import AppKit
import UserNotifications

enum Notify {
    static var available: Bool { Bundle.main.bundleIdentifier != nil }

    static func setUp(delegate: UNUserNotificationCenterDelegate) {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = delegate
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func waiting(sessionId: String, title: String, asking: Bool = false) {
        guard available, asking ? Pref.notifyWhenAsking : Pref.notifyWhenDone else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = asking ? "Asking for your permission" : "Finished — your turn"
        switch asking ? Pref.askingSound : Pref.notificationSound {
        case "default": content.sound = .default
        case "none": content.sound = nil
        case let name: content.sound = UNNotificationSound(named: UNNotificationSoundName("\(name).aiff"))
        }
        content.userInfo = ["session": sessionId]
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "waiting-\(sessionId)", content: content, trigger: nil))
    }

    static func clear(sessionId: String) {
        guard available else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["waiting-\(sessionId)"])
    }
}
