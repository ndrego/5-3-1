import Foundation
import UserNotifications

/// The in-app rest alert only plays while the app is running. This schedules a
/// local notification for the end of rest so a locked or backgrounded phone
/// still alerts. iOS doesn't show it while the app is in front, so the in-app
/// alert isn't doubled.
enum RestEndNotification {
    private static let identifier = "rest-end"

    static func requestAuthorization() async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    /// Replace any pending rest notification with one at `date`.
    @MainActor
    static func schedule(at date: Date) {
        cancel()
        // With the watch following the workout (mirrored), the watch taps the
        // wrist at the end of rest; a phone notification would mirror to the
        // watch and double it.
        guard !PhoneConnectivityManager.shared.isMirrored else { return }
        let interval = date.timeIntervalSinceNow
        guard interval > 1 else { return }

        let content = UNMutableNotificationContent()
        content.title = "Rest's over"
        content.body = "Time for your next set."
        content.sound = .default
        content.interruptionLevel = .active
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
    }

    static func cancel() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }
}
