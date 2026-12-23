import AgentMonCore
import UserNotifications

/// The Mac's own notifications. An iPhone or iPad app is only told of anything while
/// it is in front, and shows a banner then.
@MainActor final class Notifications: NSObject {
    static let shared = Notifications()

    var onOpen: ((SessionKey) -> Void)?

    #if os(macOS)
        func post(_ alert: SessionAlert) {
            let center = UNUserNotificationCenter.current()
            center.delegate = self
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.host
            content.sound = .default
            content.userInfo = [
                "server": alert.key.serverID, "target": alert.key.target, "session": alert.key.session,
            ]
            // The latest about a session replaces what was said before.
            let id = [alert.key.serverID, alert.key.target, alert.key.session].joined(separator: "/")
            let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
            Task {
                // Asks the first time, and only then.
                guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
                try? await center.add(request)
            }
        }
    #else
        func post(_ alert: SessionAlert) {}
    #endif
}

#if os(macOS)
    extension Notifications: UNUserNotificationCenterDelegate {
        nonisolated func userNotificationCenter(
            _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
        ) async {
            let info = response.notification.request.content.userInfo
            guard let server = info["server"] as? String, let target = info["target"] as? String,
                let session = info["session"] as? String
            else { return }
            await MainActor.run { onOpen?(SessionKey(serverID: server, target: target, session: session)) }
        }
    }
#endif
