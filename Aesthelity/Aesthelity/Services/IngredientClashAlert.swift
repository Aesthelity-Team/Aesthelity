import Foundation

/// The pop-up shown when a new routine analysis finds conflicting ingredients, while
/// Ingredient Clash Alerts is on in Settings. Turning the switch off only skips this pop-up;
/// the clashes are always listed in the analysis results.
struct IngredientClashAlert: Equatable {
    let title: String
    let message: String

    /// Nil when the analysis found no clashes. Both `conflict` and `caution` findings are
    /// ingredient interactions (retinol with glycolic acid comes back as a caution);
    /// allergen findings are about the person's allergies, not a clash, so they're left out.
    init?(response: AnalysisResponsePayload, productNames: [String: String]) {
        let conflicts = response.findings.filter {
            $0.outcome == .known(.conflict) || $0.outcome == .known(.caution)
        }
        guard let first = conflicts.first else { return nil }
        title = conflicts.count == 1
            ? "Ingredient clash found"
            : "\(conflicts.count) ingredient clashes found"
        let more = conflicts.count == 1
            ? "See the details in the results."
            : "See all of them in the results."
        message = "\(first.affectedProductNames(productNames)): \(first.explanation) \(more)"
    }

    /// Whether the person wants the pop-up (Settings > Notifications > Ingredient Clash Alerts).
    static func isEnabled(_ preferences: NotificationPreferences) -> Bool {
        preferences.scanAlertsEnabled
    }
}
