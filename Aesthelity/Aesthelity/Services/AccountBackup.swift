import Foundation

/// Saves everything personal to the signed-in account in one go.
/// Used by the sign-out dialog; `AccountDataView` shares the routine-building step.
@MainActor
enum AccountBackup {
    /// The routines as they are sent to the account. Older manual steps may predate embedded
    /// product snapshots, so a snapshot is added from the saved manual product when one exists.
    /// The reminder switches saved on this phone for the signed-in account, to save with the account copy.
    static func localNotificationPreferences() -> NotificationPreferences? {
        NotificationPreferencesStore().load(for: FirebaseAuthService.shared.userId)
    }

    static func routinesDocument(
        routines: [RoutineRecord],
        products: [ManualProduct],
        notifications: NotificationPreferences? = nil
    ) -> RoutineStorageDocument {
        let values = routines.map { routine in
            var value = routine
            value.steps = routine.steps.map { step in
                guard step.product == nil, let productID = step.productId,
                      let product = products.first(where: { $0.id == productID }) else { return step }
                return RoutineStepItem(id: step.id, stepNumber: step.stepNumber, title: step.title,
                                       subtitle: step.subtitle, state: step.state, hasClash: step.hasClash,
                                       productId: productID, product: RoutineProductSnapshot(product))
            }
            return value
        }
        var document = RoutineStorageDocument(routines: values)
        document.notificationPreferences = notifications
        return document
    }

    /// True when the person is signed in to a real account, the backend address is set,
    /// and every local file loads, so a save can safely be attempted.
    static func isAvailable(profile: SkinProfileStore, products: ManualProductStore, routines: RoutineStore) -> Bool {
        let auth = FirebaseAuthService.shared
        return auth.isAuthenticated && !auth.isAnonymous
            && (try? ProtectedAPIConfiguration.baseURL()) != nil
            && profile.loadError == nil && routines.loadError == nil && products.loadError == nil
    }

    /// After signing in on a phone with nothing saved, brings back the saved profile and routines.
    /// Only fills in what is empty here, so it never replaces anything the person already has.
    /// Best effort: if the account is unreachable or has nothing saved, nothing changes.
    /// Skipped when the person erased this phone while signed in (see `AccountBackupStatus`).
    @discardableResult
    static func restoreIfLocalIsEmpty(
        profile: SkinProfileStore,
        routines: RoutineStore,
        using api: AccountDataAPI,
        status: AccountBackupStatus = AccountBackupStatus()
    ) async -> Bool {
        guard !status.erasedOnPhone(for: api.identity.uid) else { return false }
        var restored = false
        if profile.loadError == nil, profile.profile.setupStatus == .notStarted,
           let saved = try? await api.load("profile", id: "skinProfile", as: SkinProfile.self),
           (try? AccountDataValidation.profile(saved)) != nil,
           (try? api.checkSession()) != nil,
           profile.profile.setupStatus == .notStarted,
           (try? profile.save(saved)) != nil {
            restored = true
        }
        // Only asked for when this phone has no routines: a phone already in use keeps its own
        // routines and reminder switches, so there's nothing to fetch.
        if routines.loadError == nil, routines.routines.isEmpty,
           let saved = try? await api.load("routines", id: "savedRoutines", as: RoutineStorageDocument.self),
           (try? AccountDataValidation.routines(saved)) != nil,
           (try? api.checkSession()) != nil {
            if routines.routines.isEmpty, !saved.routines.isEmpty,
               (try? routines.saveAll(saved.routines)) != nil {
                restored = true
            }
            // Reminder switches come back with the routines, unless this phone already has its own for the account.
            let preferences = NotificationPreferencesStore()
            let userId = api.identity.uid
            if let savedPreferences = saved.notificationPreferences, preferences.load(for: userId) == nil {
                preferences.save(savedPreferences, for: userId)
                NotificationCenter.default.post(name: .notificationPreferencesRestored, object: nil)
                restored = true
            }
        }
        return restored
    }

    /// What the account has saved. A part is nil when nothing was saved for it.
    struct SavedCopy: Equatable {
        var profile: SkinProfile?
        var routines: RoutineStorageDocument?
        var isEmpty: Bool { profile == nil && routines == nil }
    }

    /// Reads the saved profile and routines. "Nothing saved yet" is not an error;
    /// any other failure (offline, signed out) throws so nothing is replaced by mistake.
    static func fetchSavedCopy(using api: AccountDataAPI) async throws -> SavedCopy {
        let profile = try await loadIfSaved("profile", id: "skinProfile", as: SkinProfile.self, using: api)
        if let profile { try AccountDataValidation.profile(profile) }
        let routines = try await loadIfSaved("routines", id: "savedRoutines", as: RoutineStorageDocument.self, using: api)
        if let routines { try AccountDataValidation.routines(routines) }
        try api.checkSession()
        return SavedCopy(profile: profile, routines: routines)
    }

    /// Replaces what is on this phone with the saved copy, but only for the same signed-in session
    /// that fetched it.
    static func apply(
        _ copy: SavedCopy,
        profile: SkinProfileStore,
        routines: RoutineStore,
        expecting identity: AccountIdentity,
        currentIdentity: () -> AccountIdentity? = AccountIdentity.current
    ) throws {
        guard currentIdentity() == identity else { throw APIClientError.signInRequired }
        if let saved = copy.profile { try profile.save(saved) }
        if let saved = copy.routines {
            try routines.saveAll(saved.routines)
            if let savedPreferences = saved.notificationPreferences {
                NotificationPreferencesStore().save(savedPreferences, for: identity.uid)
                NotificationCenter.default.post(name: .notificationPreferencesRestored, object: nil)
            }
        }
    }

    private static func loadIfSaved<Value: Decodable>(
        _ kind: String, id: String, as type: Value.Type, using api: AccountDataAPI
    ) async throws -> Value? {
        do {
            return try await api.load(kind, id: id, as: type)
        } catch APIClientError.notFound {
            return nil
        }
    }

    /// Saves the profile, the routines and the latest analysis of each of those routines kept on
    /// this phone. Throws, and so leaves the caller signed in, if any save fails or the account
    /// session changes while saving.
    static func saveAll(
        profile: SkinProfile,
        routines: [RoutineRecord],
        products: [ManualProduct],
        notifications: NotificationPreferences? = nil,
        analyses: [SavedPersonalAnalysis] = RoutineStore.shared.analyses.all(),
        using api: AccountDataAPI
    ) async throws {
        try AccountDataValidation.profile(profile)
        let document = routinesDocument(routines: routines, products: products, notifications: notifications)
        try AccountDataValidation.routines(document)
        try await api.save(profile, kind: "profile", id: "skinProfile")
        try await api.save(document, kind: "routines", id: "savedRoutines")
        let routineIDs = Set(routines.map(\.id))
        for analysis in analyses where routineIDs.contains(analysis.routineID) {
            try await api.save(analysis, kind: "analyses", id: analysis.routineID.uuidString)
        }
        try api.checkSession()
        // Housekeeping only: a failure here never turns a successful save into an error.
        await pruneAnalyses(keepingRoutineIDs: routines.map(\.id), using: api)
    }

    /// Deletes everything saved to the account: each saved analysis, the routines (with their
    /// product details and reminder settings) and the skin profile. Nothing on this phone changes.
    /// Something already gone is fine. Any other failure throws; running it again finishes the job.
    static func deleteSavedCopy(using api: AccountDataAPI, status: AccountBackupStatus = AccountBackupStatus()) async throws {
        // The server lists at most 100 at a time, so keep going until none are left.
        for _ in 0..<50 {
            let ids: [String]
            do {
                ids = try await api.listIDs("analyses")
            } catch APIClientError.notFound {
                ids = []
            }
            if ids.isEmpty { break }
            for id in ids { try await deleteIfSaved("analyses", id: id, using: api) }
        }
        try await deleteIfSaved("routines", id: "savedRoutines", using: api)
        try await deleteIfSaved("profile", id: "skinProfile", using: api)
        try api.checkSession()
        // "Last saved" described a copy that no longer exists.
        status.clear(for: api.identity.uid)
    }

    private static func deleteIfSaved(_ kind: String, id: String, using api: AccountDataAPI) async throws {
        do {
            try await api.delete(kind, id: id)
        } catch APIClientError.notFound {
            // Already gone.
        }
    }

    /// Deletes saved analyses whose routine is no longer saved, so only the latest analysis of
    /// each current routine stays in the account.
    static func pruneAnalyses(keepingRoutineIDs routineIDs: [UUID], using api: AccountDataAPI) async {
        guard let saved = try? await api.listIDs("analyses") else { return }
        let keep = Set(routineIDs.map { $0.uuidString.lowercased() })
        for id in saved where !keep.contains(id.lowercased()) {
            try? await api.delete("analyses", id: id)
        }
    }
}
