import Foundation

extension Notification.Name {
    /// Posted after saved reminder switches are brought back from the account.
    static let notificationPreferencesRestored = Notification.Name("notificationPreferencesRestored")
    /// Posted whenever reminder switches are saved or cleared, so reminders can be rescheduled.
    static let notificationPreferencesChanged = Notification.Name("notificationPreferencesChanged")
}

/// The reminder and alert switches on the Settings screen. Weekly Skin Report is shown as
/// "Coming soon" and has no saved value; older saved copies that still include it load fine.
struct NotificationPreferences: Codable, Equatable {
    var amRoutineReminder = true
    var pmRoutineReminder = true
    /// Ingredient Clash Alerts (see `IngredientClashAlert`). The name is kept so saved copies still load.
    var scanAlertsEnabled = true
}

/// A routine's own reminder choice only takes effect while the matching switch in Settings is on.
/// Turning the Settings switch off silences every routine of that time of day without changing
/// what each routine was set up to do, so turning it back on restores their own setup.
enum RoutineReminderPolicy {
    static func settingsAllow(_ period: RoutinePeriod, preferences: NotificationPreferences) -> Bool {
        period == .am ? preferences.amRoutineReminder : preferences.pmRoutineReminder
    }

    static func isOn(_ routine: RoutineRecord, preferences: NotificationPreferences) -> Bool {
        routine.pushRemindersEnabled && settingsAllow(routine.period, preferences: preferences)
    }

    /// The switches saved on this phone for the signed-in account (all on until changed).
    @MainActor
    static func currentPreferences() -> NotificationPreferences {
        NotificationPreferencesStore().load(for: FirebaseAuthService.shared.userId) ?? NotificationPreferences()
    }
}

/// Saves notification preferences on this phone, separately for each signed-in account,
/// so one person's choices are never applied to another account on the same phone.
struct NotificationPreferencesStore {
    static let signedOutKey = "device"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func key(for userId: String?) -> String {
        "notificationPreferences.v1.\(userId ?? Self.signedOutKey)"
    }

    /// Returns nil when nothing has been saved yet (or the saved copy cannot be read).
    func load(for userId: String?) -> NotificationPreferences? {
        guard let data = defaults.data(forKey: key(for: userId)) else { return nil }
        return try? JSONDecoder().decode(NotificationPreferences.self, from: data)
    }

    func save(_ preferences: NotificationPreferences, for userId: String?) {
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        defaults.set(data, forKey: key(for: userId))
        NotificationCenter.default.post(name: .notificationPreferencesChanged, object: nil)
    }

    func clear(for userId: String?) {
        defaults.removeObject(forKey: key(for: userId))
        NotificationCenter.default.post(name: .notificationPreferencesChanged, object: nil)
    }
}
