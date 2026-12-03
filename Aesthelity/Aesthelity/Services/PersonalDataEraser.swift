import Foundation

/// Removes everything personal that this phone keeps, so the next person who uses it
/// cannot see the previous account's profile, routines, products or settings.
@MainActor
enum PersonalDataEraser {
    static func eraseAll(
        profile: SkinProfileStore,
        products: ManualProductStore,
        routines: RoutineStore,
        userId: String?,
        preferences: NotificationPreferencesStore = NotificationPreferencesStore(),
        analyses: AnalysisStore = .shared
    ) throws {
        try profile.erase()
        try products.erase()
        try routines.eraseAll()
        try analyses.eraseAll()
        preferences.clear(for: userId)
        preferences.clear(for: nil)
        // The "last saved" time describes the account's copy, not this phone, so it is kept.
    }

    /// Deletes a store's file. A file that is already missing is fine.
    nonisolated static func removeFile(at url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}
