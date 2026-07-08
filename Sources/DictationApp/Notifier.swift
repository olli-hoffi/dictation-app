import Foundation
import UserNotifications

/// Best-effort user notifications for the notices the state machine emits. Uses provisional
/// authorization (no permission prompt; notices land quietly in Notification Center). The menu-bar
/// state line stays the primary signal; this is additive and must never block or crash.
final class Notifier {
    private var available = false

    init() {
        // UNUserNotificationCenter aborts when there is no bundle (swift run / run-dev).
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundlePath.hasSuffix(".app") else {
            NSLog("[notify] no app bundle; notifications disabled (menu line only)")
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .provisional]) { granted, _ in
            self.available = granted
            NSLog("[notify] notification authorization granted=\(granted)")
        }
    }

    func post(title: String, body: String) {
        NSLog("[notice] \(title) — \(body)")
        guard available else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
