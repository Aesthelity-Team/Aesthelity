import Foundation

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
    }

    func clear(for userId: String?) {
        guard let userId else { return }
        defaults.removeObject(forKey: key(for: userId))
    }
}
