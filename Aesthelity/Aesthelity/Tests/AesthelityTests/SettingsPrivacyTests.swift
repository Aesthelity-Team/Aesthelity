//
//  SettingsPrivacyTests.swift
//  AesthelityTests
//
//  Tests for saved notification preferences and the privacy explanation (#45).
//

import Foundation
import Testing
@testable import Aesthelity

struct SettingsPrivacyTests {
    private func makeStore() -> (NotificationPreferencesStore, UserDefaults, URL) {
        let id = UUID().uuidString
        let name = "SettingsPrivacyTests.\(id)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SettingsPrivacyTests.\(id)")
        return (NotificationPreferencesStore(directory: directory, legacyDefaults: defaults), defaults, directory)
    }

    @Test func deletingScanHistoryIsRemembered() {
        let (_, defaults, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ScanHistoryStore(defaults: defaults)
        #expect(!store.isCleared)

        store.clear()

        #expect(store.isCleared)
        #expect(ScanHistoryStore(defaults: defaults).isCleared)
    }

    @Test func nothingSavedYetReturnsNil() {
        let (store, _, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(store.load(for: "user-a") == nil)
    }

    @Test func savedPreferencesComeBackExactlyAndAreStoredInProtectedFiles() {
        let (store, defaults, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let changed = NotificationPreferences(
            amRoutineReminder: false,
            pmRoutineReminder: true,
            scanAlertsEnabled: false,
            quietHoursStart: 21 * 60 + 30,
            quietHoursEnd: 8 * 60 + 15
        )
        store.save(changed, for: "user-a")
        #expect(store.load(for: "user-a") == changed)
        #expect(FileManager.default.fileExists(atPath: store.fileURL(for: "user-a").path))
        #expect(defaults.data(forKey: "notificationPreferences.v1.user-a") == nil)
    }

    @Test func savedCopiesFromBeforeWeeklyReportWasRemovedStillLoad() {
        let (store, defaults, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let older = #"{"amRoutineReminder":false,"pmRoutineReminder":true,"scanAlertsEnabled":false,"weeklySkinReportEnabled":true}"#
        defaults.set(Data(older.utf8), forKey: "notificationPreferences.v1.user-a")
        #expect(store.load(for: "user-a") == NotificationPreferences(
            amRoutineReminder: false, pmRoutineReminder: true, scanAlertsEnabled: false))
    }

    @Test func preferencesAreKeptSeparatelyPerAccount() {
        let (store, _, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        var first = NotificationPreferences()
        first.scanAlertsEnabled = false
        store.save(first, for: "user-a")
        #expect(store.load(for: "user-b") == nil)
        #expect(store.load(for: nil) == nil)
    }

    @Test func clearingRemovesOnlyThatAccountsPreferences() {
        let (store, _, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        store.save(NotificationPreferences(), for: "user-a")
        store.save(NotificationPreferences(), for: "user-b")
        store.clear(for: "user-a")
        #expect(store.load(for: "user-a") == nil)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL(for: "user-a").path))
        #expect(store.load(for: "user-b") != nil)
    }

    @Test func anUnreadableSavedCopyIsTreatedAsNothingSaved() {
        let (store, defaults, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        defaults.set(Data("not json".utf8), forKey: "notificationPreferences.v1.user-a")
        #expect(store.load(for: "user-a") == nil)
    }

    @Test func lastSavedIsRememberedPerAccountAndNotifiesOnChange() {
        let name = "SettingsPrivacyTests.status.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let status = AccountBackupStatus(defaults: defaults)
        var notifications = 0
        let observer = NotificationCenter.default.addObserver(
            forName: .accountBackupStatusChanged,
            object: nil,
            queue: nil
        ) { _ in
            notifications += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let when = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(status.lastSaved(for: "user-a") == nil)
        status.markSaved(at: when, for: "user-a")
        #expect(status.lastSaved(for: "user-a") == when)
        #expect(status.lastSaved(for: "user-b") == nil)
        status.clear(for: "user-a")
        #expect(status.lastSaved(for: "user-a") == nil)
        #expect(notifications >= 2)
    }

    @Test func privacyInformationExplainsProfileRoutineJournalReactionAndAnalysisData() {
        let titles = PrivacyInformation.topics.map(\.title)
        #expect(titles == ["Profile", "Routines", "Journal", "Reactions", "Analysis"])
        #expect(PrivacyInformation.topics.allSatisfy { !$0.body.isEmpty })
    }

    @Test func accessibilitySupportInfoExplainsVoiceOverMotionContrastAndTouchTargets() {
        let titles = AccessibilitySupportInfo.topics.map(\.title)
        #expect(titles == ["VoiceOver", "Reduce Motion", "Color contrast", "Touch targets"])
        #expect(AccessibilitySupportInfo.topics.allSatisfy { !$0.body.isEmpty })
        #expect(AccessibilitySupportInfo.topics.allSatisfy { !$0.id.isEmpty })
        let configurable = AccessibilitySupportInfo.topics.filter(\.isUserConfigurable).map(\.title)
        #expect(configurable == ["Reduce Motion"])
    }
}

// MARK: - Sign-out: erase this phone, or save to the account first

@MainActor
struct SignOutDataTests {
    private func withDirectory(_ test: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await test(directory)
    }

    @Test func eraseAllRemovesProfileRoutinesProductsAndSettingsFromThePhone() async throws {
        try await withDirectory { directory in
            let profileURL = directory.appendingPathComponent("profile.json")
            let productsURL = directory.appendingPathComponent("products.json")
            let routinesURL = directory.appendingPathComponent("routines.json")
            let profile = SkinProfileStore(fileURL: profileURL)
            let products = ManualProductStore(fileURL: productsURL)
            let routines = RoutineStore(fileURL: routinesURL)
            try profile.save(SkinProfile(skinType: .dry, concerns: [.barrierRepair], setupStatus: .completed))
            try products.save(ManualProduct(name: "My serum", brand: "My brand", category: .serum,
                                            rawIngredientList: "Aqua", ingredients: [
                                                NormalizedIngredient(originalText: "Aqua", status: .matched(ingredientID: "water"), warning: nil)
                                            ]))
            try routines.save(RoutineRecord(name: "Morning", period: .am))
            let suite = "SignOutDataTests.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let preferences = NotificationPreferencesStore(
                directory: directory.appendingPathComponent("NotificationPreferences"),
                legacyDefaults: defaults
            )
            preferences.save(NotificationPreferences(), for: "user-a")
            let analyses = routines.analyses
            try analyses.save(analysis(for: routines.routines[0].id))

            try PersonalDataEraser.eraseAll(profile: profile, products: products, routines: routines,
                                            userId: "user-a", preferences: preferences)

            #expect(profile.profile == SkinProfile())
            #expect(products.products.isEmpty)
            #expect(routines.routines.isEmpty)
            #expect(preferences.load(for: "user-a") == nil)
            #expect(analyses.all().isEmpty)
            #expect(!FileManager.default.fileExists(atPath: profileURL.path))
            #expect(!FileManager.default.fileExists(atPath: productsURL.path))
            #expect(!FileManager.default.fileExists(atPath: routinesURL.path))
            // A new launch finds nothing left behind.
            #expect(SkinProfileStore(fileURL: profileURL).profile == SkinProfile())
            #expect(ManualProductStore(fileURL: productsURL).products.isEmpty)
            #expect(RoutineStore(fileURL: routinesURL).routines.isEmpty)
        }
    }

    @Test func deletingAProductRemovesItAndEveryRoutineStepThatUsesIt() async throws {
        try await withDirectory { directory in
            let products = ManualProductStore(fileURL: directory.appendingPathComponent("products.json"))
            let routines = RoutineStore(fileURL: directory.appendingPathComponent("routines.json"))
            let serum = ManualProduct(name: "My serum", brand: nil, category: .serum, rawIngredientList: "Aqua", ingredients: [])
            let cream = ManualProduct(name: "My cream", brand: nil, category: .moisturizer, rawIngredientList: "Aqua", ingredients: [])
            try products.save(serum)
            try products.save(cream)
            // Steps point to their product by productId, as steps added from the product picker do.
            func step(_ title: String, _ product: ManualProduct?) -> RoutineStepItem {
                RoutineStepItem(stepNumber: 0, title: title, subtitle: "", state: .incomplete, hasClash: false,
                                productId: product?.id, product: product.map(RoutineProductSnapshot.init))
            }
            let morning = RoutineRecord(name: "Morning", period: .am,
                                        steps: RoutineEditor.numbered([step("Cleanser", nil), step("Serum", serum), step("Cream", cream)]))
            let evening = RoutineRecord(name: "Evening", period: .pm,
                                        steps: RoutineEditor.numbered([step("Serum", serum)]))
            let other = RoutineRecord(name: "Weekly", period: .pm, steps: RoutineEditor.numbered([step("Cream", cream)]))
            for routine in [morning, evening, other] { try routines.save(routine) }

            #expect(routines.routines(usingManualProduct: serum.id).map(\.name) == ["Morning", "Evening"])
            try routines.removeSteps(usingManualProduct: serum.id)
            try products.delete(id: serum.id)

            #expect(products.products.map(\.name) == ["My cream"])
            #expect(ManualProductStore(fileURL: directory.appendingPathComponent("products.json")).products.map(\.name) == ["My cream"])
            let saved = Dictionary(uniqueKeysWithValues: routines.routines.map { ($0.name, $0.steps) })
            #expect(saved["Morning"]?.map(\.title) == ["Cleanser", "Cream"])
            #expect(saved["Morning"]?.map(\.stepNumber) == [1, 2])
            #expect(saved["Evening"]?.isEmpty == true)
            #expect(saved["Weekly"]?.map(\.title) == ["Cream"])
            #expect(routines.routines(usingManualProduct: serum.id).isEmpty)
        }
    }

    @Test func eraseAllWorksWhenNothingWasSavedAndWhenAFileIsUnreadable() async throws {
        try await withDirectory { directory in
            let routinesURL = directory.appendingPathComponent("routines.json")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("not json".utf8).write(to: routinesURL)
            let routines = RoutineStore(fileURL: routinesURL)
            #expect(routines.loadError != nil)
            try routines.eraseAll()
            #expect(routines.loadError == nil)
            #expect(!FileManager.default.fileExists(atPath: routinesURL.path))
            try routines.eraseAll()
        }
    }

    // MARK: Save to account

    private let identity = AccountIdentity(uid: "alice", session: "session-one")
    private let url = URL(string: "https://api.example.com")!

    private struct EncodedRecord<V: Encodable>: Encodable { let id: String; let ownerUID: String; let data: V }
    private struct EncodedResponse<V: Encodable>: Encodable { let contractVersion: Int; let record: EncodedRecord<V> }

    private func reply(_ request: URLRequest, _ body: Data, status: Int = 200) -> (Data, URLResponse) {
        (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    @Test func oversizedAnalysisBackupHasActionableErrorAndKeepsLocalCopy() async throws {
        try await withDirectory { directory in
            let routineID = UUID()
            let saved = try analysis(for: routineID)
            let store = AnalysisStore(directory: directory)
            try store.save(saved)
            let api = try AccountDataAPI(baseURL: url, identity: identity, currentIdentity: { identity },
                                         token: { "valid-token" }, transport: { request in
                reply(request, Data(#"{"error":{"code":"RECORD_TOO_LARGE","message":"Too large"}}"#.utf8), status: 413)
            })
            do {
                try await api.save(saved, kind: "analyses", id: routineID.uuidString)
                Issue.record("Expected oversized backup to fail")
            } catch {
                #expect(error as? APIClientError == .recordTooLarge)
            }
            #expect(store.load(routineID: routineID)?.routineID == routineID)
        }
    }

    @Test func saveAllSavesTheProfileAndTheRoutinesToTheAccount() async throws {
        let profile = SkinProfile(skinType: .oily, concerns: [.acneProne], setupStatus: .completed)
        let routine = RoutineRecord(name: "Morning", period: .am)
        var paths: [String] = []
        let api = try AccountDataAPI(baseURL: url, identity: identity, currentIdentity: { identity },
                                     token: { "valid-token" }, transport: { request in
            paths.append(request.url?.path ?? "")
            if request.httpMethod == "GET" { return reply(request, Data(#"{"contractVersion":1,"records":[]}"#.utf8)) }
            let body = try #require(request.httpBody)
            let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            let data = try JSONSerialization.data(withJSONObject: #require(object["data"]))
            if request.url?.path.hasSuffix("/profile/skinProfile") == true {
                let saved = try JSONDecoder().decode(SkinProfile.self, from: data)
                return try reply(request, JSONEncoder().encode(
                    EncodedResponse(contractVersion: 1, record: EncodedRecord(id: "skinProfile", ownerUID: "alice", data: saved))))
            }
            let saved = try JSONDecoder().decode(RoutineStorageDocument.self, from: data)
            #expect(saved.routines.map(\.name) == ["Morning"])
            return try reply(request, JSONEncoder().encode(
                EncodedResponse(contractVersion: 1, record: EncodedRecord(id: "savedRoutines", ownerUID: "alice", data: saved))))
        })

        try await AccountBackup.saveAll(profile: profile, routines: [routine], products: [], analyses: [], using: api)

        #expect(paths == ["/api/v1/users/alice/profile/skinProfile", "/api/v1/users/alice/routines/savedRoutines",
                          "/api/v1/users/alice/analyses"])
    }

    @Test func saveAllRemovesSavedAnalysesOfRoutinesThatAreGoneAndKeepsTheRest() async throws {
        let kept = RoutineRecord(name: "Morning", period: .am)
        let goneID = UUID().uuidString
        var deleted: [String] = []
        let api = try AccountDataAPI(baseURL: url, identity: identity, currentIdentity: { identity },
                                     token: { "valid-token" }, transport: { request in
            let path = request.url?.path ?? ""
            switch request.httpMethod {
            case "GET":
                let list = #"{"contractVersion":1,"records":[{"id":"\#(kept.id.uuidString)","ownerUID":"alice"},{"id":"\#(goneID)","ownerUID":"alice"}]}"#
                return reply(request, Data(list.utf8))
            case "DELETE":
                deleted.append(path)
                let id = path.split(separator: "/").last.map(String.init) ?? ""
                return reply(request, Data(#"{"contractVersion":1,"deleted":true,"id":"\#(id)"}"#.utf8))
            default:
                let body = try #require(request.httpBody)
                let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
                let id = path.split(separator: "/").last.map(String.init) ?? ""
                let echo: [String: Any] = ["contractVersion": 1,
                                           "record": ["id": id, "ownerUID": "alice", "data": object["data"] as Any]]
                return reply(request, try JSONSerialization.data(withJSONObject: echo))
            }
        })

        try await AccountBackup.saveAll(profile: SkinProfile(skinType: .oily, concerns: [.acneProne], setupStatus: .completed), routines: [kept], products: [], analyses: [], using: api)

        #expect(deleted == ["/api/v1/users/alice/analyses/\(goneID)"])
    }

    // MARK: Analyses stay on the phone until Save to account

    /// A saved analysis built from the bundled sample finding.
    private func analysis(for routineID: UUID) throws -> SavedPersonalAnalysis {
        let url = try #require(Bundle(for: SignOutFixtureMarker.self).url(forResource: "supported_finding", withExtension: "json"))
        let response = try JSONDecoder().decode(AnalysisResponsePayload.self, from: Data(contentsOf: url))
        let request = AnalysisRequestPayload(
            contractVersion: 1, period: "pm",
            recordedAllergies: RecordedAllergiesPayload(status: "unknown", ingredientIDs: nil), products: [])
        return SavedPersonalAnalysis(schemaVersion: 1, routineID: routineID, request: request, response: response,
                                     productNames: [:], savedAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test func analysesAreKeptOnThePhoneOnePerRoutine() async throws {
        try await withDirectory { directory in
            let store = AnalysisStore(directory: directory)
            let routineID = UUID()
            #expect(store.load(routineID: routineID) == nil)

            try store.save(analysis(for: routineID))
            try store.save(analysis(for: routineID))
            try store.save(analysis(for: UUID()))

            #expect(store.load(routineID: routineID)?.routineID == routineID)
            #expect(store.all().count == 2)
            try store.eraseAll()
            #expect(store.all().isEmpty)
            try store.eraseAll()
        }
    }

    @Test func aRoutinesAnalysisIsRemovedFromThePhoneWhenTheRoutineGoes() async throws {
        try await withDirectory { directory in
            let routines = RoutineStore(fileURL: directory.appendingPathComponent("routines.json"))
            let kept = RoutineRecord(name: "Morning", period: .am)
            let deleted = RoutineRecord(name: "Evening", period: .pm)
            let replaced = RoutineRecord(name: "Weekly", period: .pm)
            try routines.save(kept)
            try routines.save(deleted)
            try routines.save(replaced)
            for routine in [kept, deleted, replaced] { try routines.analyses.save(analysis(for: routine.id)) }

            try routines.delete(id: deleted.id)
            #expect(routines.analyses.load(routineID: deleted.id) == nil)
            #expect(routines.analyses.all().count == 2)

            // Reverting to a saved copy without that routine removes its analysis too.
            try routines.saveAll([kept])
            #expect(routines.analyses.all().map(\.routineID) == [kept.id])

            try routines.eraseAll()
            #expect(routines.analyses.all().isEmpty)
        }
    }

    @Test func saveToAccountSendsTheAnalysesOfTheRoutinesBeingSaved() async throws {
        let kept = RoutineRecord(name: "Morning", period: .am)
        let goneID = UUID()
        var saved: [String] = []
        let api = try AccountDataAPI(baseURL: url, identity: identity, currentIdentity: { identity },
                                     token: { "valid-token" }, transport: { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "GET" { return reply(request, Data(#"{"contractVersion":1,"records":[]}"#.utf8)) }
            saved.append(path)
            let body = try #require(request.httpBody)
            let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            let id = path.split(separator: "/").last.map(String.init) ?? ""
            let echo: [String: Any] = ["contractVersion": 1,
                                       "record": ["id": id, "ownerUID": "alice", "data": object["data"] as Any]]
            return reply(request, try JSONSerialization.data(withJSONObject: echo))
        })

        try await AccountBackup.saveAll(
            profile: SkinProfile(skinType: .oily, concerns: [.acneProne], setupStatus: .completed),
            routines: [kept], products: [],
            analyses: [analysis(for: kept.id), analysis(for: goneID)], using: api)

        #expect(saved == ["/api/v1/users/alice/profile/skinProfile", "/api/v1/users/alice/routines/savedRoutines",
                          "/api/v1/users/alice/analyses/\(kept.id.uuidString)"])
    }

    // MARK: Delete the account copy

    @Test func deletingTheAccountCopyRemovesAnalysesRoutinesAndProfileButNotThePhone() async throws {
        try await withDirectory { directory in
            let routines = RoutineStore(fileURL: directory.appendingPathComponent("routines.json"))
            try routines.save(RoutineRecord(name: "Morning", period: .am))
            let suite = "SignOutDataTests.delete.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let status = AccountBackupStatus(defaults: defaults)
            status.markSaved(for: "alice")

            var analyses = ["a1", "a2"]
            var deleted: [String] = []
            let api = try AccountDataAPI(baseURL: url, identity: identity, currentIdentity: { identity },
                                         token: { "valid-token" }, transport: { request in
                let path = request.url?.path ?? ""
                if request.httpMethod == "GET", path.hasSuffix("/journal") {
                    return reply(request, Data(#"{"contractVersion":1,"records":[]}"#.utf8))
                }
                if request.httpMethod == "GET" {
                    let records = analyses.map { #"{"id":"\#($0)","ownerUID":"alice"}"# }.joined(separator: ",")
                    return reply(request, Data(#"{"contractVersion":1,"records":[\#(records)]}"#.utf8))
                }
                let id = path.split(separator: "/").last.map(String.init) ?? ""
                // The profile was never saved: the server says it isn't there.
                if id == "skinProfile" { return reply(request, Data("{}".utf8), status: 404) }
                deleted.append(path)
                analyses.removeAll { $0 == id }
                return reply(request, Data(#"{"contractVersion":1,"deleted":true,"id":"\#(id)"}"#.utf8))
            })

            try await AccountBackup.deleteSavedCopy(using: api, status: status)

            #expect(deleted == ["/api/v1/users/alice/analyses/a1", "/api/v1/users/alice/analyses/a2",
                                "/api/v1/users/alice/routines/savedRoutines"])
            #expect(status.lastSaved(for: "alice") == nil)
            #expect(routines.routines.map(\.name) == ["Morning"])
        }
    }

    @Test func aFailedAccountCopyDeletionReportsTheErrorAndKeepsLastSaved() async throws {
        let suite = "SignOutDataTests.deleteFails.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let status = AccountBackupStatus(defaults: defaults)
        status.markSaved(for: "alice")
        let api = try AccountDataAPI(baseURL: url, identity: identity, currentIdentity: { identity },
                                     token: { "valid-token" }, transport: { request in
            try reply(request, Data("{}".utf8), status: 503)
        })

        await #expect(throws: (any Error).self) {
            try await AccountBackup.deleteSavedCopy(using: api, status: status)
        }
        #expect(status.lastSaved(for: "alice") != nil)
    }

    @Test func saveAllFailsWhenTheServerRefusesSoTheCallerStaysSignedIn() async throws {
        let api = try AccountDataAPI(baseURL: url, identity: identity, currentIdentity: { identity },
                                     token: { "valid-token" }, transport: { request in
            try reply(request, Data("{}".utf8), status: 503)
        })
        await #expect(throws: (any Error).self) {
            try await AccountBackup.saveAll(profile: SkinProfile(), routines: [], products: [], using: api)
        }
    }

    @Test func saveAllRejectsInvalidRoutinesBeforeSendingAnything() async throws {
        var sent = 0
        let api = try AccountDataAPI(baseURL: url, identity: identity, currentIdentity: { identity },
                                     token: { "valid-token" }, transport: { request in
            sent += 1
            return try reply(request, Data("{}".utf8))
        })
        let blankName = RoutineRecord(name: "   ", period: .am)
        await #expect(throws: (any Error).self) {
            try await AccountBackup.saveAll(profile: SkinProfile(), routines: [blankName], products: [], using: api)
        }
        #expect(sent == 0)
    }

    // MARK: Restore after signing in

    private func restoreAPI(profile: SkinProfile, document: RoutineStorageDocument, calls: @escaping (String) -> Void) throws -> AccountDataAPI {
        try AccountDataAPI(baseURL: url, identity: identity, currentIdentity: { identity },
                           token: { "valid-token" }, transport: { request in
            let path = request.url?.path ?? ""
            calls(path)
            if path.hasSuffix("/profile/skinProfile") {
                return try reply(request, JSONEncoder().encode(
                    EncodedResponse(contractVersion: 1, record: EncodedRecord(id: "skinProfile", ownerUID: "alice", data: profile))))
            }
            return try reply(request, JSONEncoder().encode(
                EncodedResponse(contractVersion: 1, record: EncodedRecord(id: "savedRoutines", ownerUID: "alice", data: document))))
        })
    }

    @Test func restoreFillsAnEmptyPhoneFromTheAccount() async throws {
        try await withDirectory { directory in
            let profileStore = SkinProfileStore(fileURL: directory.appendingPathComponent("profile.json"))
            let routineStore = RoutineStore(fileURL: directory.appendingPathComponent("routines.json"))
            try profileStore.save(.skipped)
            let saved = SkinProfile(skinType: .dry, concerns: [.barrierRepair], setupStatus: .completed)
            let document = RoutineStorageDocument(routines: [RoutineRecord(name: "Morning", period: .am)])
            let api = try restoreAPI(profile: saved, document: document, calls: { _ in })

            let restored = await AccountBackup.restoreIfLocalIsEmpty(profile: profileStore, routines: routineStore, using: api)

            #expect(restored)
            #expect(profileStore.profile == saved)
            #expect(routineStore.routines.map(\.name) == ["Morning"])
        }
    }

    @Test func automaticRestoreKeepsAProfileThatWasExplicitlyClearedOnThisPhone() async throws {
        try await withDirectory { directory in
            let profileStore = SkinProfileStore(fileURL: directory.appendingPathComponent("profile.json"))
            let routineStore = RoutineStore(fileURL: directory.appendingPathComponent("routines.json"))
            try profileStore.save(.skipped)
            let suite = "SignOutDataTests.profile-cleared.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let status = AccountBackupStatus(defaults: defaults)
            status.markProfileClearedOnPhone(for: "alice")
            var requested: [String] = []
            let api = try restoreAPI(
                profile: SkinProfile(skinType: .dry, concerns: [.barrierRepair], setupStatus: .completed),
                document: RoutineStorageDocument(routines: []),
                calls: { requested.append($0) })

            await AccountBackup.restoreIfLocalIsEmpty(profile: profileStore, routines: routineStore, using: api, status: status)

            #expect(profileStore.profile == .skipped)
            #expect(!requested.contains(where: { $0.hasSuffix("/profile/skinProfile") }))
        }
    }

    @Test func afterErasingThePhoneWhileSignedInTheAccountCopyIsntRestoredAutomatically() async throws {
        try await withDirectory { directory in
            let profileStore = SkinProfileStore(fileURL: directory.appendingPathComponent("profile.json"))
            let routineStore = RoutineStore(fileURL: directory.appendingPathComponent("routines.json"))
            let suite = "SignOutDataTests.erased.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let status = AccountBackupStatus(defaults: defaults)
            let saved = SkinProfile(skinType: .dry, concerns: [.barrierRepair], setupStatus: .completed)
            let api = try restoreAPI(profile: saved,
                                     document: RoutineStorageDocument(routines: [RoutineRecord(name: "Morning", period: .am)]),
                                     calls: { _ in })

            status.markErasedOnPhone(for: "alice")
            #expect(await AccountBackup.restoreIfLocalIsEmpty(profile: profileStore, routines: routineStore, using: api, status: status) == false)
            #expect(profileStore.profile == SkinProfile())
            #expect(routineStore.routines.isEmpty)

            // Signing out clears the choice, so the next sign-in restores as usual.
            status.clearErasedOnPhone(for: "alice")
            #expect(await AccountBackup.restoreIfLocalIsEmpty(profile: profileStore, routines: routineStore, using: api, status: status))
            #expect(profileStore.profile == saved)
        }
    }

    @Test func restoreNeverReplacesWhatIsAlreadyOnThePhone() async throws {
        try await withDirectory { directory in
            let profileStore = SkinProfileStore(fileURL: directory.appendingPathComponent("profile.json"))
            let routineStore = RoutineStore(fileURL: directory.appendingPathComponent("routines.json"))
            let mine = SkinProfile(skinType: .oily, concerns: [.acneProne], setupStatus: .completed)
            try profileStore.save(mine)
            try routineStore.save(RoutineRecord(name: "Mine", period: .pm))
            var requested: [String] = []
            let api = try restoreAPI(
                profile: SkinProfile(skinType: .dry, concerns: [], setupStatus: .completed),
                document: RoutineStorageDocument(routines: [RoutineRecord(name: "Other", period: .am)]),
                calls: { requested.append($0) })

            let restored = await AccountBackup.restoreIfLocalIsEmpty(profile: profileStore, routines: routineStore, using: api)

            #expect(!restored)
            #expect(requested.isEmpty)
            #expect(profileStore.profile == mine)
            #expect(routineStore.routines.map(\.name) == ["Mine"])
        }
    }

    // MARK: Read the saved copy for Revert

    /// Serves `existing` for reads (or a 404 when nil) and records what was written.
    private func accountWithRoutines(
        existing: RoutineStorageDocument?,
        saved: SkinProfile? = nil,
        written: @escaping (RoutineStorageDocument) -> Void
    ) throws -> AccountDataAPI {
        try AccountDataAPI(baseURL: url, identity: identity, currentIdentity: { identity },
                           token: { "valid-token" }, transport: { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "PUT" {
                let body = try #require(request.httpBody)
                let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
                let data = try JSONSerialization.data(withJSONObject: #require(object["data"]))
                let document = try JSONDecoder().decode(RoutineStorageDocument.self, from: data)
                written(document)
                return try reply(request, JSONEncoder().encode(
                    EncodedResponse(contractVersion: 1, record: EncodedRecord(id: "savedRoutines", ownerUID: "alice", data: document))))
            }
            if path.hasSuffix("/profile/skinProfile") {
                guard let saved else { return reply(request, Data("{}".utf8), status: 404) }
                return try reply(request, JSONEncoder().encode(
                    EncodedResponse(contractVersion: 1, record: EncodedRecord(id: "skinProfile", ownerUID: "alice", data: saved))))
            }
            guard let existing else { return reply(request, Data("{}".utf8), status: 404) }
            return try reply(request, JSONEncoder().encode(
                EncodedResponse(contractVersion: 1, record: EncodedRecord(id: "savedRoutines", ownerUID: "alice", data: existing))))
        })
    }

    @Test func theSavedCopyIsReadAndNothingSavedIsNotAnError() async throws {
        let profile = SkinProfile(skinType: .dry, concerns: [.barrierRepair], setupStatus: .completed)
        let document = RoutineStorageDocument(routines: [RoutineRecord(name: "Morning", period: .am)])
        let full = try accountWithRoutines(existing: document, saved: profile, written: { _ in })
        let copy = try await AccountBackup.fetchSavedCopy(using: full)
        #expect(copy.profile == profile)
        #expect(copy.routines?.routines.map(\.name) == ["Morning"])
        #expect(!copy.isEmpty)

        let empty = try accountWithRoutines(existing: nil, saved: nil, written: { _ in })
        #expect(try await AccountBackup.fetchSavedCopy(using: empty).isEmpty)
    }

    @Test func revertReplacesThePhoneOnlyForTheSameSignedInSession() async throws {
        try await withDirectory { directory in
            let profileStore = SkinProfileStore(fileURL: directory.appendingPathComponent("profile.json"))
            let routineStore = RoutineStore(fileURL: directory.appendingPathComponent("routines.json"))
            try routineStore.save(RoutineRecord(name: "Changed since saving", period: .pm))
            let saved = AccountBackup.SavedCopy(
                profile: SkinProfile(skinType: .dry, concerns: [], setupStatus: .completed),
                routines: RoutineStorageDocument(routines: [RoutineRecord(name: "Saved", period: .am)]))

            #expect(throws: (any Error).self) {
                try AccountBackup.apply(saved, profile: profileStore, routines: routineStore,
                                        expecting: identity, currentIdentity: { AccountIdentity(uid: "bob", session: "other") })
            }
            #expect(routineStore.routines.map(\.name) == ["Changed since saving"])

            try AccountBackup.apply(saved, profile: profileStore, routines: routineStore,
                                    expecting: identity, currentIdentity: { identity })
            #expect(routineStore.routines.map(\.name) == ["Saved"])
            #expect(profileStore.profile == saved.profile)
        }
    }

    @Test func profileRoutineCardsSummarizeTheRealSteps() {
        let step = { (number: Int, title: String) in
            RoutineStepItem(stepNumber: number, title: title, subtitle: "Step \(number)", state: .incomplete)
        }
        let routine = RoutineRecord(name: "Morning glow", period: .am,
                                    steps: [step(1, "Cleanser"), step(2, "Serum")])
        #expect(ProfileView.stepSummary(routine) == "Cleanser · Serum")
        #expect(ProfileView.stepSummary(RoutineRecord(name: "Empty", period: .pm)) == "No steps yet")
    }

    @Test func makeCurrentSwitchesWhichRoutineHomeAndProfileUse() async throws {
        try await withDirectory { directory in
            let store = RoutineStore(fileURL: directory.appendingPathComponent("routines.json"))
            let morning = RoutineRecord(name: "Morning Routine", period: .am)
            let glow = RoutineRecord(name: "Morning glow", period: .am)
            let evening = RoutineRecord(name: "Evening", period: .pm)
            try store.save(morning)
            try store.save(glow)
            try store.save(evening)
            #expect(store.currentRoutines.map(\.name) == ["Morning Routine", "Evening"])
            #expect(store.isCurrent(morning) && !store.isCurrent(glow))

            try store.makeCurrent(id: glow.id)

            #expect(store.currentRoutines.map(\.name) == ["Morning glow", "Evening"])
            #expect(store.routines.count == 3)
            #expect(RoutineStore(fileURL: store.fileURL).currentRoutines.map(\.name) == ["Morning glow", "Evening"])
        }
    }

    @Test func reminderSwitchesAreSavedWithTheAccountCopyButNotInThePhonesRoutineFile() async throws {
        try await withDirectory { directory in
            let chosen = NotificationPreferences(amRoutineReminder: false, pmRoutineReminder: true,
                                                 scanAlertsEnabled: false)

            let document = AccountBackup.routinesDocument(
                routines: [RoutineRecord(name: "Morning", period: .am)], products: [], notifications: chosen)
            let decoded = try JSONDecoder().decode(RoutineStorageDocument.self, from: JSONEncoder().encode(document))
            #expect(decoded.notificationPreferences == chosen)

            // The phone's own routine file does not carry them.
            let store = RoutineStore(fileURL: directory.appendingPathComponent("routines.json"))
            try store.save(RoutineRecord(name: "Morning", period: .am))
            let onDisk = try JSONDecoder().decode(RoutineStorageDocument.self,
                                                  from: Data(contentsOf: store.fileURL))
            #expect(onDisk.notificationPreferences == nil)
        }
    }

    @Test func turningOffAReminderSwitchInSettingsSilencesThatTimeOfDayOnly() {
        let morning = RoutineRecord(name: "Morning", period: .am, pushRemindersEnabled: true)
        let evening = RoutineRecord(name: "Evening", period: .pm, pushRemindersEnabled: true)
        let ownOff = RoutineRecord(name: "Own off", period: .am, pushRemindersEnabled: false)
        var preferences = NotificationPreferences()
        #expect(RoutineReminderPolicy.isOn(morning, preferences: preferences))
        #expect(!RoutineReminderPolicy.isOn(ownOff, preferences: preferences))

        preferences.amRoutineReminder = false

        #expect(!RoutineReminderPolicy.isOn(morning, preferences: preferences))
        #expect(RoutineReminderPolicy.isOn(evening, preferences: preferences))
        #expect(morning.pushRemindersEnabled)  // the routine keeps its own choice
    }

    @Test func clearingTheCurrentRoutineLeavesThatTimeOfDayWithNone() async throws {
        try await withDirectory { directory in
            let store = RoutineStore(fileURL: directory.appendingPathComponent("routines.json"))
            try store.save(RoutineRecord(name: "Morning Routine", period: .am))
            try store.save(RoutineRecord(name: "Morning glow", period: .am))
            try store.save(RoutineRecord(name: "Evening", period: .pm))

            try store.clearCurrent(for: .am)

            #expect(store.currentRoutine(for: .am) == nil)
            #expect(store.currentRoutine(for: .pm)?.name == "Evening")
            #expect(store.routines.count == 3)
        }
    }
}

/// Finds this test bundle, for the bundled sample analysis.
private final class SignOutFixtureMarker {}
