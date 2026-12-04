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
    static let defaultQuietHoursStart = 22 * 60
    static let defaultQuietHoursEnd = 7 * 60

    var amRoutineReminder = true
    var pmRoutineReminder = true
    /// Ingredient Clash Alerts (see `IngredientClashAlert`). The name is kept so saved copies still load.
    var scanAlertsEnabled = true
    /// Quiet hours, in minutes after midnight. Routines with quiet hours on don't remind between
    /// these times. The window can cross midnight (10 PM to 7 AM by default).
    var quietHoursStart = NotificationPreferences.defaultQuietHoursStart
    var quietHoursEnd = NotificationPreferences.defaultQuietHoursEnd

    /// Quiet hours as shown to people, e.g. "10:00 PM to 7:00 AM".
    var quietHoursLabel: String {
        "\(Self.timeLabel(quietHoursStart)) to \(Self.timeLabel(quietHoursEnd))"
    }

    static func timeLabel(_ minutes: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let date = calendar.date(byAdding: .minute, value: minutes, to: Date(timeIntervalSinceReferenceDate: 0))!
        var style = Date.FormatStyle.dateTime.hour().minute()
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }
}

extension NotificationPreferences {
    private enum CodingKeys: String, CodingKey {
        case amRoutineReminder, pmRoutineReminder, scanAlertsEnabled, quietHoursStart, quietHoursEnd
    }

    /// Fields missing from older saved copies keep their defaults instead of discarding the whole copy.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = NotificationPreferences()
        amRoutineReminder = try values.decodeIfPresent(Bool.self, forKey: .amRoutineReminder) ?? defaults.amRoutineReminder
        pmRoutineReminder = try values.decodeIfPresent(Bool.self, forKey: .pmRoutineReminder) ?? defaults.pmRoutineReminder
        scanAlertsEnabled = try values.decodeIfPresent(Bool.self, forKey: .scanAlertsEnabled) ?? defaults.scanAlertsEnabled
        quietHoursStart = try values.decodeIfPresent(Int.self, forKey: .quietHoursStart) ?? defaults.quietHoursStart
        quietHoursEnd = try values.decodeIfPresent(Int.self, forKey: .quietHoursEnd) ?? defaults.quietHoursEnd
    }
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

/// Saves notification preferences on this phone with `.completeFileProtection`, separately for
/// each signed-in account, so one person's choices are never applied to another account on the
/// same phone and stay protected when the device is locked.
struct NotificationPreferencesStore {
    static let signedOutKey = "device"
    static let defaultDirectory = URL.applicationSupportDirectory
        .appendingPathComponent("NotificationPreferences")

    let directory: URL
    private let legacyDefaults: UserDefaults

    init(
        directory: URL = NotificationPreferencesStore.defaultDirectory,
        legacyDefaults: UserDefaults = .standard
    ) {
        self.directory = directory
        self.legacyDefaults = legacyDefaults
    }

    private func key(for userId: String?) -> String {
        "notificationPreferences.v1.\(userId ?? Self.signedOutKey)"
    }

    func fileURL(for userId: String?) -> URL {
        let filename: String
        if let userId {
            let encoded = userId.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "user"
            filename = "user-\(encoded).json"
        } else {
            filename = "\(Self.signedOutKey).json"
        }
        return directory.appendingPathComponent(filename)
    }

    /// Returns nil when nothing has been saved yet (or the saved copy cannot be read).
    func load(for userId: String?) -> NotificationPreferences? {
        if let data = try? Data(contentsOf: fileURL(for: userId)) {
            return try? JSONDecoder().decode(NotificationPreferences.self, from: data)
        }
        guard let legacyData = legacyDefaults.data(forKey: key(for: userId)) else { return nil }
        return try? JSONDecoder().decode(NotificationPreferences.self, from: legacyData)
    }

    func save(_ preferences: NotificationPreferences, for userId: String?) {
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileURL(for: userId), options: [.atomic, .completeFileProtection])
            legacyDefaults.removeObject(forKey: key(for: userId))
        } catch {
            return
        }
        NotificationCenter.default.post(name: .notificationPreferencesChanged, object: nil)
    }

    func clear(for userId: String?) {
        try? PersonalDataEraser.removeFile(at: fileURL(for: userId))
        legacyDefaults.removeObject(forKey: key(for: userId))
        NotificationCenter.default.post(name: .notificationPreferencesChanged, object: nil)
    }
}
