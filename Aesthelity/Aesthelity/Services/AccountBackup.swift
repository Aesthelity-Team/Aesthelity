import Foundation

/// One month of the skin journal as it is saved to the account: `users/{uid}/journal/{YYYY-MM}`.
/// A month holds at most 31 entries, which keeps each saved document well under the server's size limit.
struct JournalMonthDocument: Codable, Equatable {
    var schemaVersion = 1
    var month: String
    var entries: [JournalEntry]
}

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
        journal: JournalStore? = nil,
        using api: AccountDataAPI,
        status: AccountBackupStatus = AccountBackupStatus()
    ) async -> Bool {
        guard !status.erasedOnPhone(for: api.identity.uid) else { return false }
        var restored = false
        if profile.loadError == nil,
           let saved = await fetchForRestore(
               isEmpty: {
                   !status.profileClearedOnPhone(for: api.identity.uid)
                       && profile.profile.setupStatus != .completed
               },
               fetch: { try await api.load("profile", id: "skinProfile", as: SkinProfile.self) },
               validate: AccountDataValidation.profile,
               using: api
           ),
           (try? profile.save(saved)) != nil {
            restored = true
        }
        // Only asked for when this phone has no routines: a phone already in use keeps its own
        // routines and reminder switches, so there's nothing to fetch.
        if routines.loadError == nil,
           let saved = await fetchForRestore(
               isEmpty: { routines.routines.isEmpty },
               fetch: { try await api.load("routines", id: "savedRoutines", as: RoutineStorageDocument.self) },
               validate: AccountDataValidation.routines,
               using: api
           ) {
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
        // Same rule for the journal: only a phone with no entries gets the saved ones.
        if let journal, journal.loadError == nil,
           let saved = await fetchForRestore(
               isEmpty: { journal.entries.isEmpty },
               fetch: { try await fetchJournal(using: api) },
               validate: { _ in },
               using: api
           ),
           (try? journal.replaceAll(saved)) != nil {
            restored = true
        }
        return restored
    }

    /// Fetches a saved value to restore onto an empty phone, but only when `isEmpty()` still holds
    /// right before returning it — guarding against another save landing on this phone while the
    /// fetch was in flight. Nil on any failure, or if local stopped being empty; this whole path is
    /// best effort and a no-op restore is indistinguishable from one that failed.
    private static func fetchForRestore<Value>(
        isEmpty: () -> Bool,
        fetch: () async throws -> Value?,
        validate: (Value) throws -> Void,
        using api: AccountDataAPI
    ) async -> Value? {
        guard isEmpty(), let saved = try? await fetch(), (try? validate(saved)) != nil,
              (try? api.checkSession()) != nil, isEmpty() else { return nil }
        return saved
    }

    /// What the account has saved. A part is nil when nothing was saved for it.
    struct SavedCopy: Equatable {
        var profile: SkinProfile?
        var routines: RoutineStorageDocument?
        /// Every saved journal entry, newest first. Nil when the journal wasn't asked for; an empty
        /// array (as opposed to nil) means the account's journal was checked and has no entries.
        var journal: [JournalEntry]?
        var isEmpty: Bool { profile == nil && routines == nil && journal == nil }
    }

    /// Reads the saved profile and routines. "Nothing saved yet" is not an error;
    /// any other failure (offline, signed out) throws so nothing is replaced by mistake.
    static func fetchSavedCopy(using api: AccountDataAPI, includeJournal: Bool = false) async throws -> SavedCopy {
        let profile = try await loadIfSaved("profile", id: "skinProfile", as: SkinProfile.self, using: api)
        if let profile { try AccountDataValidation.profile(profile) }
        let routines = try await loadIfSaved("routines", id: "savedRoutines", as: RoutineStorageDocument.self, using: api)
        if let routines { try AccountDataValidation.routines(routines) }
        var journal: [JournalEntry]?
        // An empty result still means the journal was checked, so it must stay distinguishable
        // from "wasn't asked for" — otherwise reverting to an intentionally emptied account
        // journal would leave whatever is on the phone untouched.
        if includeJournal { journal = try await fetchJournal(using: api) ?? [] }
        try api.checkSession()
        return SavedCopy(profile: profile, routines: routines, journal: journal)
    }

    /// The saved journal, every month together and newest first. Nil when no month is saved.
    /// A saved month that doesn't pass the checks throws, so a damaged copy never replaces the phone's journal.
    static func fetchJournal(using api: AccountDataAPI) async throws -> [JournalEntry]? {
        let months: [String]
        do {
            months = try await api.listIDs("journal")
        } catch APIClientError.notFound {
            return nil
        }
        if months.isEmpty { return nil }
        var entries: [JournalEntry] = []
        for month in months.sorted(by: >) {
            let document = try await api.load("journal", id: month, as: JournalMonthDocument.self)
            try AccountDataValidation.journal(document)
            guard document.month == month else { throw APIClientError.invalidResponse }
            entries += document.entries
        }
        guard entries.count <= JournalStore.maximumEntries else { throw APIClientError.invalidResponse }
        return entries.sorted { $0.day > $1.day }
    }

    /// The journal grouped into the monthly documents saved to the account, newest month first.
    static func journalDocuments(_ entries: [JournalEntry]) -> [JournalMonthDocument] {
        Dictionary(grouping: entries.map { $0.normalized() }, by: { $0.day.monthKey })
            .map { JournalMonthDocument(month: $0.key, entries: $0.value.sorted { $0.day > $1.day }) }
            .sorted { $0.month > $1.month }
    }

    /// Replaces what is on this phone with the saved copy, but only for the same signed-in session
    /// that fetched it. All-or-nothing: if any part fails partway through, whatever was already
    /// applied is rolled back to what was on the phone before this call, so a failure never leaves
    /// profile, journal and routines out of sync with each other.
    static func apply(
        _ copy: SavedCopy,
        profile: SkinProfileStore,
        routines: RoutineStore,
        journal: JournalStore? = nil,
        expecting identity: AccountIdentity,
        currentIdentity: () -> AccountIdentity? = AccountIdentity.current
    ) throws {
        guard currentIdentity() == identity else { throw APIClientError.signInRequired }
        let previousProfile = profile.profile
        let previousRoutines = routines.routines
        let previousJournal = journal?.entries
        do {
            if let saved = copy.profile { try profile.save(saved) }
            if let saved = copy.journal { try journal?.replaceAll(saved) }
            if let saved = copy.routines {
                try routines.saveAll(saved.routines)
                if let savedPreferences = saved.notificationPreferences {
                    NotificationPreferencesStore().save(savedPreferences, for: identity.uid)
                    NotificationCenter.default.post(name: .notificationPreferencesRestored, object: nil)
                }
            }
        } catch {
            try? profile.save(previousProfile)
            try? routines.saveAll(previousRoutines)
            if let previousJournal { try? journal?.replaceAll(previousJournal) }
            throw error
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
        journal: [JournalEntry]? = nil,
        using api: AccountDataAPI
    ) async throws {
        try AccountDataValidation.profile(profile)
        // Nil leaves the account's journal alone; an array (even an empty one) makes it match the phone.
        let journalMonths = journal.map(journalDocuments)
        for month in journalMonths ?? [] { try AccountDataValidation.journal(month) }
        let document = routinesDocument(routines: routines, products: products, notifications: notifications)
        try AccountDataValidation.routines(document)
        try await api.save(profile, kind: "profile", id: "skinProfile")
        try await api.save(document, kind: "routines", id: "savedRoutines")
        let routineIDs = Set(routines.map(\.id))
        for analysis in analyses where routineIDs.contains(analysis.routineID) {
            try await api.save(analysis, kind: "analyses", id: analysis.routineID.uuidString)
        }
        for month in journalMonths ?? [] {
            try await api.save(month, kind: "journal", id: month.month)
        }
        try api.checkSession()
        // Housekeeping only: a failure here never turns a successful save into an error.
        await pruneAnalyses(keepingRoutineIDs: routines.map(\.id), using: api)
        if let journalMonths {
            await pruneJournal(keepingMonths: journalMonths.map(\.month), using: api)
        }
    }

    /// Deletes everything saved to the account: each saved analysis and journal month, the routines
    /// (with their product details and reminder settings) and the skin profile. Nothing on this phone changes.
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
        for _ in 0..<50 {
            let months: [String]
            do {
                months = try await api.listIDs("journal")
            } catch APIClientError.notFound {
                months = []
            }
            if months.isEmpty { break }
            for month in months { try await deleteIfSaved("journal", id: month, using: api) }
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

    /// Deletes saved journal months that no longer have entries on this phone.
    static func pruneJournal(keepingMonths months: [String], using api: AccountDataAPI) async {
        guard let saved = try? await api.listIDs("journal") else { return }
        for id in saved where !months.contains(id) {
            try? await api.delete("journal", id: id)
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
