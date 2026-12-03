import Foundation

/// Remembers whether the person deleted their scan history from Settings.
/// Scanning is still a preview, so the history is the sample list on the Scan screen;
/// once deleted it stays hidden.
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
