import AgentMonCore
import UserNotifications

/// The Mac's own notifications. An iPhone or iPad app is only told of anything while
/// it is in front, and shows a banner then.
@MainActor final class Notifications: NSObject {
    static let shared = Notifications()

    /// The sessions whose notifications were clicked, the one that started the app
    /// included.
    let opened: AsyncStream<SessionKey>
    private let open: AsyncStream<SessionKey>.Continuation

    private override init() {
        (opened, open) = AsyncStream.makeStream(of: SessionKey.self)
    }

    #if os(macOS)
        func post(_ alert: SessionAlert) {
            let center = UNUserNotificationCenter.current()
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.host
            content.sound = .default
            // The latest about a session replaces what was said before.
            let request = UNNotificationRequest(identifier: alert.key.jsonText, content: content, trigger: nil)
            Task {
                // Asks the first time, and only then.
                guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
                try? await center.add(request)
            }
        }

        /// Another hub can have a session of the same name on a server with the same id.
        func removeAll() { UNUserNotificationCenter.current().removeAllDeliveredNotifications() }
    #else
        func post(_ alert: SessionAlert) {}
        func removeAll() {}
    #endif
}

#if os(macOS)
    extension Notifications: UNUserNotificationCenterDelegate {
        nonisolated func userNotificationCenter(
            _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
        ) async {
            guard let key = SessionKey(jsonText: response.notification.request.identifier) else { return }
            await MainActor.run { _ = open.yield(key) }
        }
    }
#endif

/// Called before the app has finished launching, or the click on a notification that
/// launched it is lost.
@MainActor public func receiveNotifications() {
    #if os(macOS)
        UNUserNotificationCenter.current().delegate = Notifications.shared
    #endif
}
