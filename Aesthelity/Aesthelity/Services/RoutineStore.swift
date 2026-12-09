//
//  RoutineStore.swift
//  Aesthelity
//
//  Persistent file-backed store for user skincare routines.
//

import Combine
import Foundation

/// Root document format for stored routines with schema versioning.
public struct RoutineStorageDocument: Codable, Equatable {
    public var schemaVersion: Int
    public var routines: [RoutineRecord]
    /// Reminder switches saved with the account copy (not written to the phone's own routine file).
    var notificationPreferences: NotificationPreferences?

    public init(schemaVersion: Int = 1, routines: [RoutineRecord] = []) {
        self.schemaVersion = schemaVersion
        self.routines = routines
    }
}

@MainActor
public final class RoutineStore: ObservableObject {
    public nonisolated static let defaultFileURL = URL.applicationSupportDirectory
        .appendingPathComponent("Routines/routines.json")

    public static let shared = RoutineStore(fileURL:
        ProcessInfo.processInfo.arguments.contains("--rt02-ui-testing")
            ? URL.applicationSupportDirectory.appendingPathComponent("RT02UITests/routines.json")
            : defaultFileURL
    )

    @Published public private(set) var routines: [RoutineRecord] = []
    @Published public private(set) var loadError: String?
    public let fileURL: URL
    /// Analyses of these routines kept on this phone, removed when their routine goes.
    let analyses: AnalysisStore

    public enum StoreError: Error, LocalizedError, Equatable {
        case unsupportedSchemaVersion
        case corruptedData
        case routineNotFound

        public var errorDescription: String? {
            switch self {
            case .unsupportedSchemaVersion:
                return "Unsupported routine storage schema version."
            case .corruptedData:
                return "Saved routine data is corrupted or invalid."
            case .routineNotFound:
                return "The requested routine was not found."
            }
        }
    }

    public init(fileURL: URL = RoutineStore.defaultFileURL) {
        self.fileURL = fileURL
        self.analyses = AnalysisStore(directory: AnalysisStore.directory(nextTo: fileURL))
        load()
    }

    public func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            routines = []
            loadError = nil
            return
        }

        do {
            let data = try Data(contentsOf: fileURL)
            guard !data.isEmpty else {
                throw StoreError.corruptedData
            }

            if let doc = try? JSONDecoder().decode(RoutineStorageDocument.self, from: data) {
                guard doc.schemaVersion == 1 else {
                    throw StoreError.unsupportedSchemaVersion
                }
                routines = doc.routines
                loadError = nil
            } else if let legacyList = try? JSONDecoder().decode([RoutineRecord].self, from: data) {
                routines = legacyList
                loadError = nil
            } else {
                throw StoreError.corruptedData
            }
        } catch let error as StoreError {
            routines = []
            loadError = error.errorDescription
        } catch {
            routines = []
            loadError = "Your saved routines could not be loaded."
        }
    }

    /// Saves a new routine, or updates an existing routine if one with the same ID already exists.
    public func save(_ routine: RoutineRecord) throws {
        var updatedRoutines = routines
        if let index = updatedRoutines.firstIndex(where: { $0.id == routine.id }) {
            updatedRoutines[index] = routine
        } else {
            updatedRoutines.append(routine)
        }
        try persist(routines: updatedRoutines)
        enqueueCloudSave(routine)
    }

    /// Repair legacy steps only by exact product identity; never replace an existing snapshot.
    func restoreMissingIngredientSnapshots(from products: [ProductDetailItem]) throws {
        var updated = routines
        var changed: [RoutineRecord] = []
        for index in updated.indices {
            var repaired = false
            updated[index].steps = updated[index].steps.map { step in
                guard step.product == nil, let id = step.productId,
                      let product = products.first(where: { $0.id == id && !$0.ingredients.isEmpty }) else { return step }
                repaired = true
                return RoutineStepItem(id: step.id, stepNumber: step.stepNumber, title: step.title,
                    subtitle: step.subtitle, state: step.state, hasClash: step.hasClash,
                    productId: step.productId, product: product.resolvedRoutineSnapshot)
            }
            if repaired { changed.append(updated[index]) }
        }
        guard !changed.isEmpty else { return }
        try persist(routines: updated)
        for routine in changed { enqueueCloudSave(routine) }
    }

    /// Explicitly updates an existing routine, throwing if the routine ID is not found.
    public func update(_ routine: RoutineRecord) throws {
        var updatedRoutines = routines
        guard let index = updatedRoutines.firstIndex(where: { $0.id == routine.id }) else {
            throw StoreError.routineNotFound
        }
        updatedRoutines[index] = routine
        try persist(routines: updatedRoutines)
        enqueueCloudSave(routine)
    }

    /// The routine Home uses for a time of day: the first active routine for it, or none.
    public func currentRoutine(for period: RoutinePeriod) -> RoutineRecord? {
        routines.first(where: { $0.period == period && $0.status == .active })
    }

    /// The current morning routine, then the current evening routine (either can be missing).
    public var currentRoutines: [RoutineRecord] {
        [RoutinePeriod.am, .pm].compactMap { currentRoutine(for: $0) }
    }

    public func isCurrent(_ routine: RoutineRecord) -> Bool {
        currentRoutine(for: routine.period)?.id == routine.id
    }

    /// Makes a routine the one Home uses for its time of day: it moves ahead of the others for
    /// that period, and those others become not current.
    public func makeCurrent(id: UUID) throws {
        guard let index = routines.firstIndex(where: { $0.id == id }) else {
            throw StoreError.routineNotFound
        }
        var reordered = routines
        var chosen = reordered.remove(at: index)
        chosen.status = .active
        for position in reordered.indices where reordered[position].period == chosen.period {
            reordered[position].status = .paused
        }
        let firstSamePeriod = reordered.firstIndex(where: { $0.period == chosen.period }) ?? reordered.count
        reordered.insert(chosen, at: firstSamePeriod)
        try persistStatusChange(reordered)
    }

    /// Leaves a time of day with no current routine (for someone who has none that morning or evening).
    public func clearCurrent(for period: RoutinePeriod) throws {
        var updated = routines
        for position in updated.indices where updated[position].period == period {
            updated[position].status = .paused
        }
        try persistStatusChange(updated)
    }

    /// Saves locally, then uploads only the routines whose status changed. Only one routine per
    /// time of day stays active, so the status alone tells a restored device which one is current.
    private func persistStatusChange(_ updated: [RoutineRecord]) throws {
        let previousStatus = Dictionary(routines.map { ($0.id, $0.status) }, uniquingKeysWith: { first, _ in first })
        try persist(routines: updated)
        for routine in updated where previousStatus[routine.id] != routine.status {
            enqueueCloudSave(routine)
        }
    }

    /// Saves the given list of routines to disk atomically.
    public func saveAll(_ newRoutines: [RoutineRecord]) throws {
        try persist(routines: newRoutines)
    }

    /// The routines with a step that uses this hand-entered product.
    public func routines(usingManualProduct id: UUID) -> [RoutineRecord] {
        routines.filter { $0.steps.contains { Self.step($0, usesManualProduct: id) } }
    }

    /// Removes every step that uses this hand-entered product, renumbering what's left.
    public func removeSteps(usingManualProduct id: UUID) throws {
        let affected = Set(routines(usingManualProduct: id).map(\.id))
        guard !affected.isEmpty else { return }
        let updated = routines.map { routine -> RoutineRecord in
            guard affected.contains(routine.id) else { return routine }
            var changed = routine
            changed.steps = RoutineEditor.numbered(routine.steps.filter { !Self.step($0, usesManualProduct: id) })
            return changed
        }
        try persist(routines: updated)
        for routine in updated where affected.contains(routine.id) {
            enqueueCloudSave(routine)
        }
    }

    /// Steps point to their product by `productId`, the same ID used for products in the database.
    private static func step(_ step: RoutineStepItem, usesManualProduct id: UUID) -> Bool {
        step.productId == id
    }

    /// Deletes a routine by its UUID.
    public func delete(id: UUID) throws {
        var updatedRoutines = routines
        guard let index = updatedRoutines.firstIndex(where: { $0.id == id }) else {
            throw StoreError.routineNotFound
        }
        updatedRoutines.remove(at: index)
        try persist(routines: updatedRoutines)
        enqueueCloudDelete(id: id)
    }

    /// Adds a product step to the first routine for `period`, creating that routine if needed.
    @discardableResult
    public func addProduct(
        title: String,
        subtitle: String,
        period: RoutinePeriod,
        productId: UUID?,
        product: RoutineProductSnapshot? = nil
    ) throws -> RoutineRecord {
        let periodName = period == .am ? "Morning" : "Evening"
        if let existing = currentRoutine(for: period) {
            var updated = existing
            let newStep = RoutineStepItem(
                stepNumber: updated.steps.count + 1,
                title: title,
                subtitle: subtitle,
                state: .incomplete,
                hasClash: false,
                productId: productId,
                product: product
            )
            updated.steps.append(newStep)
            try save(updated)
            return updated
        }

        let newRoutine = RoutineRecord(
            name: "\(periodName) Routine",
            period: period,
            steps: [
                RoutineStepItem(
                    stepNumber: 1,
                    title: title,
                    subtitle: subtitle,
                    state: .incomplete,
                    hasClash: false,
                    productId: productId,
                    product: product
                )
            ]
        )
        try save(newRoutine)
        return newRoutine
    }

    private func enqueueCloudSave(_ routine: RoutineRecord) {
        guard CloudSyncConfiguration.isEnabled else { return }
        CloudSyncConfiguration.noteSyncInvocation()
        guard let userId = FirebaseAuthService.shared.userId else { return }
        Task {
            await FirestoreSyncService.shared.saveRoutine(routine, for: userId)
        }
    }

    private func enqueueCloudDelete(id: UUID) {
        guard CloudSyncConfiguration.isEnabled else { return }
        CloudSyncConfiguration.noteSyncInvocation()
        guard let userId = FirebaseAuthService.shared.userId else { return }
        Task {
            await FirestoreSyncService.shared.deleteRoutine(id: id, for: userId)
        }
    }

    /// Resets routines to empty and updates the persisted file.
    public func resetToEmpty() throws {
        try persist(routines: [])
    }

    /// Removes every saved routine from this phone, including an unreadable saved file.
    public func eraseAll() throws {
        try PersonalDataEraser.removeFile(at: fileURL)
        try analyses.eraseAll()
        routines = []
        loadError = nil
    }

    /// Seeds sample default routines and persists them.
    public func seedDefaults() throws {
        try persist(routines: RoutineStore.defaultSampleRoutines)
    }

    /// Internal persistence helper using atomic write.
    private func persist(routines: [RoutineRecord]) throws {
        // Preserve unreadable or newer-version data until it is recovered explicitly.
        guard loadError == nil else { throw StoreError.corruptedData }
        let doc = RoutineStorageDocument(schemaVersion: 1, routines: routines)
        let data = try JSONEncoder().encode(doc)
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        self.routines = routines
        self.loadError = nil
        // A deleted (or replaced) routine's analysis shouldn't stay behind on the phone.
        // Best effort: the routines are already saved, so a failure here isn't an error.
        try? analyses.removeAll(except: Set(routines.map(\.id)))
    }

    /// Status decides which routine Home shows (`currentRoutine(for:)`): one active routine per
    /// time of day, so AM Glow and PM Repair are on Home and Weekly Exfoliate is not.
    public static let defaultSampleRoutines: [RoutineRecord] = [
        RoutineRecord(
            name: "AM Glow",
            period: .am,
            status: .active,
            frequency: .everyDay,
            reminderTime: "7:00 AM",
            steps: [
                RoutineStepItem(stepNumber: 1, title: "Gentle Cleanser", subtitle: "Purifying · Step 1", state: .incomplete),
                RoutineStepItem(stepNumber: 2, title: "Vitamin C Serum", subtitle: "Brightening · Step 2", state: .incomplete),
                RoutineStepItem(stepNumber: 3, title: "Daily Moisturizer", subtitle: "Hydration · Step 3", state: .incomplete),
                RoutineStepItem(stepNumber: 4, title: "SPF 46", subtitle: "Protection · Step 4", state: .incomplete)
            ]
        ),
        RoutineRecord(
            name: "PM Repair",
            period: .pm,
            status: .active,
            frequency: .everyOtherDay,
            reminderTime: "9:00 PM",
            steps: [
                RoutineStepItem(stepNumber: 1, title: "Micellar Pre-Cleanse", subtitle: "Dissolve makeup · Step 1", state: .incomplete),
                RoutineStepItem(stepNumber: 2, title: "Gentle Foaming Wash", subtitle: "Deep cleanse · Step 2", state: .incomplete),
                RoutineStepItem(stepNumber: 3, title: "Hyaluronic Acid", subtitle: "Hydrate · Step 3", state: .incomplete),
                RoutineStepItem(stepNumber: 4, title: "Barrier Night Cream", subtitle: "Barrier seal · Step 4", state: .incomplete),
                RoutineStepItem(stepNumber: 5, title: "Lip Sleep Mask", subtitle: "Nourish · Step 5", state: .incomplete)
            ]
        ),
        RoutineRecord(
            name: "Weekly Exfoliate",
            period: .pm,
            status: .paused,
            frequency: .twoTimesAWeek,
            reminderTime: "8:30 PM",
            activeDays: [.tue, .fri],
            steps: [
                RoutineStepItem(stepNumber: 1, title: "Gentle Cleanser", subtitle: "Prep surface · Step 1", state: .incomplete),
                RoutineStepItem(stepNumber: 2, title: "AHA/BHA Solution", subtitle: "Chemical exfoliation · Step 2", state: .incomplete),
                RoutineStepItem(stepNumber: 3, title: "Cica Soothing Gel", subtitle: "Calm and hydrate · Step 3", state: .incomplete)
            ]
        )
    ]
}

public typealias RoutineRepository = RoutineStore
public typealias RoutinePersistenceModel = RoutineStorageDocument

// MARK: - Routine Database Service Protocol

/// Abstract database service protocol for routine persistence operations.
/// Conforming types support local disk database storage or remote databases (such as Firebase Firestore).
public protocol RoutineDatabaseService: AnyObject {
    func fetchRoutines() throws -> [RoutineRecord]
    func saveRoutine(_ routine: RoutineRecord) throws
    func updateRoutine(_ routine: RoutineRecord) throws
    func deleteRoutine(id: UUID) throws
    func resetRoutines() throws
}

extension RoutineStore: RoutineDatabaseService {
    public func fetchRoutines() throws -> [RoutineRecord] {
        load()
        if let error = loadError {
            throw StoreError.corruptedData
        }
        return routines
    }

    public func saveRoutine(_ routine: RoutineRecord) throws {
        try save(routine)
    }

    public func updateRoutine(_ routine: RoutineRecord) throws {
        try update(routine)
    }

    public func deleteRoutine(id: UUID) throws {
        try delete(id: id)
    }

    public func resetRoutines() throws {
        try resetToEmpty()
    }
}

// MARK: - Database / Document Mapping

extension RoutineStepItem {
    /// Serializes routine step item to database/document dictionary (Firestore-compatible).
    public func toDatabaseDictionary() -> [String: Any] {
        var dict: [String: Any] = [
            "id": id.uuidString,
            "stepNumber": stepNumber,
            "title": title,
            "subtitle": subtitle,
            "state": state.rawValue,
            "hasClash": hasClash
        ]
        if let productId = productId {
            dict["productId"] = productId.uuidString
        }
        // The ingredient snapshot is what routine analysis reads. Without it a
        // synced routine comes back with no ingredients and saved analyses
        // no longer match, so keep it (as JSON text) in the cloud copy.
        if let product,
           let data = try? JSONEncoder().encode(product),
           let json = String(data: data, encoding: .utf8) {
            dict["productSnapshotJSON"] = json
        }
        return dict
    }

    /// Deserializes routine step item from database/document dictionary.
    public init?(fromDatabaseDictionary dict: [String: Any]) {
        guard let idString = dict["id"] as? String,
              let id = UUID(uuidString: idString),
              let stepNumber = dict["stepNumber"] as? Int,
              let title = dict["title"] as? String,
              let subtitle = dict["subtitle"] as? String,
              let stateString = dict["state"] as? String,
              let state = StepState(rawValue: stateString) else {
            return nil
        }
        let hasClash = dict["hasClash"] as? Bool ?? false
        var productId: UUID? = nil
        if let prodString = dict["productId"] as? String {
            productId = UUID(uuidString: prodString)
        }
        var snapshot: RoutineProductSnapshot? = nil
        if let json = dict["productSnapshotJSON"] as? String, let data = json.data(using: .utf8) {
            snapshot = try? JSONDecoder().decode(RoutineProductSnapshot.self, from: data)
        }
        self.init(
            id: id,
            stepNumber: stepNumber,
            title: title,
            subtitle: subtitle,
            state: state,
            hasClash: hasClash,
            productId: productId,
            product: snapshot
        )
    }
}

extension RoutineRecord {
    /// Cloud copies saved before snapshots were synced have no ingredient data.
    /// Keep the local snapshot for the same step so a sync never strips it.
    /// Returns the merged routine and whether anything was restored.
    func restoringSnapshots(from local: RoutineRecord?) -> (routine: RoutineRecord, restored: Bool) {
        guard let local else { return (self, false) }
        var restored = false
        var merged = self
        merged.steps = steps.map { step in
            guard step.product == nil,
                  let snapshot = local.steps.first(where: { $0.id == step.id })?.product else { return step }
            restored = true
            return RoutineStepItem(id: step.id, stepNumber: step.stepNumber, title: step.title,
                                   subtitle: step.subtitle, state: step.state, hasClash: step.hasClash,
                                   productId: step.productId, product: snapshot)
        }
        return (merged, restored)
    }
}

extension RoutineRecord {
    /// Serializes routine record to database/document dictionary (Firestore-compatible).
    public func toDatabaseDictionary() -> [String: Any] {
        [
            "id": id.uuidString,
            "name": name,
            "period": period.rawValue,
            "status": status.rawValue,
            "frequency": frequency.rawValue,
            "reminderTime": reminderTime,
            "activeDays": Array(activeDays.map { $0.rawValue }),
            "steps": steps.map { $0.toDatabaseDictionary() },
            "pushRemindersEnabled": pushRemindersEnabled,
            "leadTime": leadTime.rawValue,
            "quietHoursEnabled": quietHoursEnabled
        ]
    }

    /// Deserializes routine record from database/document dictionary.
    public init?(fromDatabaseDictionary dict: [String: Any]) {
        guard let idString = dict["id"] as? String,
              let id = UUID(uuidString: idString),
              let name = dict["name"] as? String else {
            return nil
        }
        let periodString = dict["period"] as? String ?? RoutinePeriod.am.rawValue
        let period = RoutinePeriod(rawValue: periodString) ?? .am
        
        let statusString = dict["status"] as? String ?? RoutineStatus.active.rawValue
        let status = RoutineStatus(rawValue: statusString) ?? .active
        
        let freqString = dict["frequency"] as? String ?? RoutineFrequency.everyDay.rawValue
        let frequency = RoutineFrequency(rawValue: freqString) ?? .everyDay
        
        let reminderTime = dict["reminderTime"] as? String ?? "7:00 AM"
        
        let daysStrings = dict["activeDays"] as? [String] ?? []
        let activeDays = Set(daysStrings.compactMap { RoutineWeekday(rawValue: $0) })
        
        let stepDicts = dict["steps"] as? [[String: Any]] ?? []
        let steps = stepDicts.compactMap { RoutineStepItem(fromDatabaseDictionary: $0) }
            .sorted { $0.stepNumber < $1.stepNumber }
        
        let pushRemindersEnabled = dict["pushRemindersEnabled"] as? Bool ?? true
        let leadTimeString = dict["leadTime"] as? String ?? NotificationLeadTime.atTime.rawValue
        let leadTime = NotificationLeadTime(rawValue: leadTimeString) ?? .atTime
        let quietHoursEnabled = dict["quietHoursEnabled"] as? Bool ?? true

        self.init(
            id: id,
            name: name,
            period: period,
            status: status,
            frequency: frequency,
            reminderTime: reminderTime,
            activeDays: activeDays.isEmpty ? [.mon, .tue, .wed, .thu, .fri, .sat, .sun] : activeDays,
            steps: steps,
            pushRemindersEnabled: pushRemindersEnabled,
            leadTime: leadTime,
            quietHoursEnabled: quietHoursEnabled
        )
    }
}
