import Foundation

extension Notification.Name {
    /// Posted whenever an account's saved-copy timestamp changes (saved or deleted).
    static let accountBackupStatusChanged = Notification.Name("accountBackupStatusChanged")
}

/// Remembers when each account last saved to its account, so Settings can show "Last saved".
struct AccountBackupStatus {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func key(for userId: String) -> String { "accountBackup.lastSaved.v1.\(userId)" }

    func lastSaved(for userId: String?) -> Date? {
        guard let userId else { return nil }
        return defaults.object(forKey: key(for: userId)) as? Date
    }

    func markSaved(at date: Date = Date(), for userId: String) {
        defaults.set(date, forKey: key(for: userId))
        NotificationCenter.default.post(name: .accountBackupStatusChanged, object: nil)
    }

    func clear(for userId: String?) {
        guard let userId else { return }
        defaults.removeObject(forKey: key(for: userId))
        NotificationCenter.default.post(name: .accountBackupStatusChanged, object: nil)
    }

    // MARK: Erased while signed in

    private func erasedKey(for userId: String) -> String { "accountBackup.erasedOnPhone.v1.\(userId)" }

    /// The person erased this phone's data while signed in, so the account copy shouldn't be put
    /// back automatically. Revert to last saved still brings it back on request.
    func markErasedOnPhone(for userId: String?) {
        guard let userId else { return }
        defaults.set(true, forKey: erasedKey(for: userId))
    }

    func erasedOnPhone(for userId: String?) -> Bool {
        guard let userId else { return false }
        return defaults.bool(forKey: erasedKey(for: userId))
    }

    /// Signing out ends that choice: signing in again restores as usual.
    func clearErasedOnPhone(for userId: String?) {
        guard let userId else { return }
        defaults.removeObject(forKey: erasedKey(for: userId))
    }

    // MARK: Profile cleared on this phone

    private func clearedProfileKey(for userId: String) -> String { "accountBackup.profileClearedOnPhone.v1.\(userId)" }

    func markProfileClearedOnPhone(for userId: String?) {
        guard let userId else { return }
        defaults.set(true, forKey: clearedProfileKey(for: userId))
    }

    func profileClearedOnPhone(for userId: String?) -> Bool {
        guard let userId else { return false }
        return defaults.bool(forKey: clearedProfileKey(for: userId))
    }

}
