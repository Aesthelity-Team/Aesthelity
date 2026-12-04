import Foundation
import UserNotifications

/// Hands the planned routine reminders to iOS. Each run replaces every routine reminder this
/// app scheduled before, so turning something off (or erasing the phone at sign-out) removes it.
@MainActor
enum RoutineReminderScheduler {
    static func reschedule(routines: [RoutineRecord], preferences: NotificationPreferences) async {
        let center = UNUserNotificationCenter.current()
        let stale = await center.pendingNotificationRequests()
            .map(\.identifier)
            .filter { $0.hasPrefix(RoutineReminderPlanner.idPrefix) }
        center.removePendingNotificationRequests(withIdentifiers: stale)

        let plan = RoutineReminderPlanner.plan(routines: routines, preferences: preferences)
        // Only ask for permission once there is actually something to remind about.
        guard !plan.isEmpty, await isAllowed(center) else { return }

        for reminder in plan {
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = reminder.body
            content.sound = .default
            let trigger = UNCalendarNotificationTrigger(dateMatching: reminder.components, repeats: reminder.repeats)
            try? await center.add(UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger))
        }
    }

    private static func isAllowed(_ center: UNUserNotificationCenter) async -> Bool {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        case .denied:
            return false
        default:
            return true
        }
    }
}
