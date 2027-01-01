import UserNotifications

/// Tells on the iPhone itself that a backup has started, and how it ended.
@MainActor
final class BackupNotice: NSObject, UNUserNotificationCenterDelegate {
    static let shared = BackupNotice()

    /// One notification, so the end takes the place of the start.
    private static let id = "backup"

    /// Each change waits for the one before it, so they can't overtake each other.
    private var last: Task<Void, Never>?

    /// Must happen at launch, or nothing shows while the app is open.
    func register() {
        UNUserNotificationCenter.current().delegate = self
    }

    /// Asks once. Later calls just return what was answered.
    func ask() {
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) }
    }

    func show(_ text: String) {
        let before = last
        last = Task {
            await before?.value
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = "iPhoto"
            content.body = text
            try? await center.add(UNNotificationRequest(identifier: Self.id, content: content, trigger: nil))
        }
    }

    func clear() {
        let before = last
        last = Task {
            await before?.value
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.id])
        }
    }

    /// So that a background task isn't ended before the last words are out.
    func finished() async {
        await last?.value
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}
