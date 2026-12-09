import Foundation

/// Retains the legacy cleared flag while sample scan history is removed from the app UI.
struct ScanHistoryStore {
    static let clearedKey = "scanHistory.cleared.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var isCleared: Bool {
        defaults.bool(forKey: Self.clearedKey)
    }

    func clear() {
        defaults.set(true, forKey: Self.clearedKey)
    }
}
