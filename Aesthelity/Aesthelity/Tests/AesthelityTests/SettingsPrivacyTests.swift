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
    private func makeStore() -> (NotificationPreferencesStore, UserDefaults) {
        let name = "SettingsPrivacyTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return (NotificationPreferencesStore(defaults: defaults), defaults)
    }

    @Test func deletingScanHistoryIsRemembered() {
        let (_, defaults) = makeStore()
        let store = ScanHistoryStore(defaults: defaults)
        #expect(!store.isCleared)

        store.clear()

        #expect(store.isCleared)
        #expect(ScanHistoryStore(defaults: defaults).isCleared)
    }

    @Test func nothingSavedYetReturnsNil() {
        let (store, _) = makeStore()
        #expect(store.load(for: "user-a") == nil)
    }

    @Test func savedPreferencesComeBackExactly() {
        let (store, _) = makeStore()
        let changed = NotificationPreferences(
            amRoutineReminder: false,
            pmRoutineReminder: true,
            scanAlertsEnabled: false
        )
        store.save(changed, for: "user-a")
        #expect(store.load(for: "user-a") == changed)
    }

    @Test func savedCopiesFromBeforeWeeklyReportWasRemovedStillLoad() {
        let (store, defaults) = makeStore()
        let older = #"{"amRoutineReminder":false,"pmRoutineReminder":true,"scanAlertsEnabled":false,"weeklySkinReportEnabled":true}"#
        defaults.set(Data(older.utf8), forKey: "notificationPreferences.v1.user-a")
        #expect(store.load(for: "user-a") == NotificationPreferences(
            amRoutineReminder: false, pmRoutineReminder: true, scanAlertsEnabled: false))
    }

    @Test func preferencesAreKeptSeparatelyPerAccount() {
        let (store, _) = makeStore()
        var first = NotificationPreferences()
        first.scanAlertsEnabled = false
        store.save(first, for: "user-a")
        #expect(store.load(for: "user-b") == nil)
        #expect(store.load(for: nil) == nil)
    }

    @Test func clearingRemovesOnlyThatAccountsPreferences() {
        let (store, _) = makeStore()
        store.save(NotificationPreferences(), for: "user-a")
        store.save(NotificationPreferences(), for: "user-b")
        store.clear(for: "user-a")
        #expect(store.load(for: "user-a") == nil)
        #expect(store.load(for: "user-b") != nil)
    }

    @Test func anUnreadableSavedCopyIsTreatedAsNothingSaved() {
        let (store, defaults) = makeStore()
        defaults.set(Data("not json".utf8), forKey: "notificationPreferences.v1.user-a")
        #expect(store.load(for: "user-a") == nil)
    }

    @Test func lastSavedIsRememberedPerAccount() {
        let name = "SettingsPrivacyTests.status.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let status = AccountBackupStatus(defaults: defaults)
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(status.lastSaved(for: "user-a") == nil)
        status.markSaved(at: when, for: "user-a")
        #expect(status.lastSaved(for: "user-a") == when)
        #expect(status.lastSaved(for: "user-b") == nil)
        status.clear(for: "user-a")
        #expect(status.lastSaved(for: "user-a") == nil)
    }

    @Test func privacyInformationExplainsProfileRoutineReactionAndAnalysisData() {
        let titles = PrivacyInformation.topics.map(\.title)
        #expect(titles == ["Profile", "Routines", "Reactions", "Analysis"])
        #expect(PrivacyInformation.topics.allSatisfy { !$0.body.isEmpty })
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
            let preferences = NotificationPreferencesStore(defaults: defaults)
            preferences.save(NotificationPreferences(), for: "user-a")

            try PersonalDataEraser.eraseAll(profile: profile, products: products, routines: routines,
                                            userId: "user-a", preferences: preferences)

            #expect(profile.profile == SkinProfile())
            #expect(products.products.isEmpty)
            #expect(routines.routines.isEmpty)
            #expect(preferences.load(for: "user-a") == nil)
            #expect(!FileManager.default.fileExists(atPath: profileURL.path))
            #expect(!FileManager.default.fileExists(atPath: productsURL.path))
            #expect(!FileManager.default.fileExists(atPath: routinesURL.path))
            // A new launch finds nothing left behind.
            #expect(SkinProfileStore(fileURL: profileURL).profile == SkinProfile())
            #expect(ManualProductStore(fileURL: productsURL).products.isEmpty)
            #expect(RoutineStore(fileURL: routinesURL).routines.isEmpty)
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

        try await AccountBackup.saveAll(profile: profile, routines: [routine], products: [], using: api)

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

        try await AccountBackup.saveAll(profile: SkinProfile(skinType: .oily, concerns: [.acneProne], setupStatus: .completed), routines: [kept], products: [], using: api)

        #expect(deleted == ["/api/v1/users/alice/analyses/\(goneID)"])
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
            let saved = SkinProfile(skinType: .dry, concerns: [.barrierRepair], setupStatus: .completed)
            let document = RoutineStorageDocument(routines: [RoutineRecord(name: "Morning", period: .am)])
            let api = try restoreAPI(profile: saved, document: document, calls: { _ in })

            let restored = await AccountBackup.restoreIfLocalIsEmpty(profile: profileStore, routines: routineStore, using: api)

            #expect(restored)
            #expect(profileStore.profile == saved)
            #expect(routineStore.routines.map(\.name) == ["Morning"])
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

// MARK: - Routine reminders

/// Which routine reminders get scheduled, and when.
struct RoutineReminderPlannerTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// Wednesday, 2 December 2026, 12:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_796_212_800)

    private func plan(_ routines: [RoutineRecord], preferences: NotificationPreferences = NotificationPreferences()) -> [PlannedReminder] {
        RoutineReminderPlanner.plan(routines: routines, preferences: preferences, now: now, calendar: calendar)
    }

    private func routine(
        _ name: String = "Glow",
        period: RoutinePeriod = .am,
        status: RoutineStatus = .active,
        frequency: RoutineFrequency = .everyDay,
        time: String = "8:00 AM",
        days: Set<RoutineWeekday> = [],
        reminders: Bool = true,
        lead: NotificationLeadTime = .atTime,
        quietHours: Bool = true
    ) -> RoutineRecord {
        RoutineRecord(name: name, period: period, status: status, frequency: frequency, reminderTime: time,
                      activeDays: days, pushRemindersEnabled: reminders, leadTime: lead, quietHoursEnabled: quietHours)
    }

    // MARK: Which routines remind

    @Test func everyRoutineRemindsWhetherOrNotItIsOnHome() {
        let reminders = plan([
            routine("Glow"),
            routine("Backup", status: .paused),
            routine("Night", period: .pm, time: "9:00 PM")
        ])
        #expect(reminders.map(\.title) == ["Glow", "Backup", "Night"])
        #expect(reminders[0].components == DateComponents(hour: 8, minute: 0))
        #expect(reminders[0].repeats)
        #expect(reminders[0].body == "Time for your morning routine.")
    }

    @Test func aRoutineWithItsOwnReminderOffDoesNotRemind() {
        #expect(plan([routine(reminders: false)]).isEmpty)
    }

    @Test func turningOffTheSettingsSwitchSilencesThatTimeOfDayOnly() {
        var preferences = NotificationPreferences()
        preferences.amRoutineReminder = false
        let reminders = plan([routine("Glow"), routine("Night", period: .pm, time: "9:00 PM")], preferences: preferences)
        #expect(reminders.map(\.title) == ["Night"])
    }

    // MARK: When they fire

    @Test func leadTimeMovesTheReminderEarlier() throws {
        let reminder = try #require(plan([routine(time: "8:00 AM", lead: .min15)]).first)
        #expect(reminder.components == DateComponents(hour: 7, minute: 45))
        #expect(reminder.body == "Your morning routine starts in 15 minutes.")
    }

    @Test func quietHoursMoveEarlyRemindersToSevenAndLateOnesToNineFortyFive() throws {
        let early = try #require(plan([routine(time: "7:00 AM", lead: .hour1)]).first)
        #expect(early.components == DateComponents(hour: 7, minute: 0))

        let late = try #require(plan([routine(period: .pm, time: "10:30 PM")]).first)
        #expect(late.components == DateComponents(hour: 21, minute: 45))
    }

    @Test func quietHoursFollowTheTimesChosenInSettings() throws {
        var preferences = NotificationPreferences()
        preferences.quietHoursStart = 21 * 60
        preferences.quietHoursEnd = 8 * 60
        let late = try #require(plan([routine(period: .pm, time: "9:30 PM")], preferences: preferences).first)
        #expect(late.components == DateComponents(hour: 20, minute: 45))
        let early = try #require(plan([routine(time: "7:30 AM")], preferences: preferences).first)
        #expect(early.components == DateComponents(hour: 8, minute: 0))
    }

    /// Quiet hours 1:00 PM (780) to 3:00 PM (900), in minutes after midnight.
    @Test(arguments: [
        (810, 765),  // 1:30 PM is nearer the start: 15 minutes before it, 12:45 PM
        (870, 900),  // 2:30 PM is nearer the end: when it ends, 3:00 PM
        (660, 660),  // 11:00 AM is outside: unchanged
        (900, 900)   // 3:00 PM, the end itself, is outside
    ] as [(Int, Int)])
    func daytimeQuietHoursMoveToTheNearerEdge(_ minutes: Int, _ expected: Int) {
        #expect(RoutineReminderPlanner.outsideQuietHours(minutes, start: 780, end: 900) == expected)
    }

    @Test func quietHoursWithTheSameStartAndEndAreOff() {
        #expect(RoutineReminderPlanner.outsideQuietHours(23 * 60, start: 22 * 60, end: 22 * 60) == 23 * 60)
    }

    @Test func quietHoursSavedBeforeTheyCouldBeChangedLoadAsTheDefaults() throws {
        let older = #"{"amRoutineReminder":false,"pmRoutineReminder":true,"scanAlertsEnabled":true}"#
        let decoded = try JSONDecoder().decode(NotificationPreferences.self, from: Data(older.utf8))
        #expect(decoded.amRoutineReminder == false)
        #expect(decoded.quietHoursStart == 22 * 60)
        #expect(decoded.quietHoursEnd == 7 * 60)
        #expect(decoded.quietHoursLabel.contains("10:00"))
    }

    @Test func withoutQuietHoursTheReminderKeepsItsTime() throws {
        let reminder = try #require(plan([routine(time: "7:00 AM", lead: .hour1, quietHours: false)]).first)
        #expect(reminder.components == DateComponents(hour: 6, minute: 0))
    }

    @Test func aLeadTimeBeforeMidnightMovesWeeklyRemindersToTheDayBefore() {
        let reminders = plan([routine(frequency: .onceAWeek, time: "12:30 AM", days: [.tue],
                                      lead: .hour1, quietHours: false)])
        // Tuesday 12:30 AM minus an hour is Monday 11:30 PM (weekday 2).
        #expect(reminders.map(\.components) == [DateComponents(hour: 23, minute: 30, weekday: 2)])
    }

    // MARK: How often

    @Test func weeklyRoutinesRemindOnEachChosenDay() {
        let reminders = plan([routine(frequency: .twoTimesAWeek, days: [.fri, .tue])])
        #expect(reminders.map(\.components) == [
            DateComponents(hour: 8, minute: 0, weekday: 3),
            DateComponents(hour: 8, minute: 0, weekday: 6)
        ])
        #expect(reminders.allSatisfy { $0.repeats })
    }

    @Test func weeklyRoutinesWithNoChosenDaysDoNotRemind() {
        #expect(plan([routine(frequency: .onceAWeek, days: [])]).isEmpty)
    }

    @Test func monthlyRoutinesRemindOnTheChosenDayAndTime() throws {
        var monthly = routine(frequency: .onceAMonth, time: "6:30 PM", days: [.sat, .mon])
        monthly.monthDay = 15
        let reminder = try #require(plan([monthly]).first)
        #expect(reminder.components == DateComponents(day: 15, hour: 18, minute: 30))
        #expect(reminder.repeats)
    }

    @Test func aMonthlyLeadTimeBeforeMidnightMovesToTheDayBeforeExceptOnTheFirst() throws {
        var monthly = routine(frequency: .onceAMonth, time: "12:30 AM", lead: .hour1, quietHours: false)
        monthly.monthDay = 10
        #expect(try #require(plan([monthly]).first).components == DateComponents(day: 9, hour: 23, minute: 30))
        monthly.monthDay = 1
        #expect(try #require(plan([monthly]).first).components == DateComponents(day: 1, hour: 0, minute: 0))
    }

    @Test func monthDaysStayWithinTheFirstToTheTwentyEighth() throws {
        #expect(RoutineRecord(name: "Mask", monthDay: 31).monthDay == 28)
        #expect(RoutineRecord(name: "Mask", monthDay: 0).monthDay == 1)
        // Routines saved before the day could be chosen use the 1st.
        let older = try JSONDecoder().decode(RoutineRecord.self, from: Data(#"{"name":"Mask","frequency":"Once a month"}"#.utf8))
        #expect(older.monthDay == 1)
        #expect(older.scheduleSummary == "Monthly on the 1st · 7:00 AM")
    }

    @Test func everyOtherDaySchedulesTheNextTwoWeeksTwoDaysApart() throws {
        let reminders = plan([routine(frequency: .everyOtherDay, time: "6:00 PM", quietHours: false)])
        #expect(reminders.count == 7)
        #expect(reminders.allSatisfy { !$0.repeats })
        let dates = try reminders.map { try #require(calendar.date(from: $0.components)) }
        #expect(dates.allSatisfy { $0 > now })
        for (earlier, later) in zip(dates, dates.dropFirst()) {
            #expect(later.timeIntervalSince(earlier) == 2 * 24 * 60 * 60)
        }
        #expect(Set(reminders.map(\.id)).count == reminders.count)
    }

    // MARK: Saved times

    @Test(arguments: [("7:00 AM", 420), ("12:30 AM", 30), ("12:00 PM", 720), ("9:45 PM", 1305)])
    func savedTimesAreRead(_ text: String, _ minutes: Int) {
        #expect(RoutineReminderPlanner.minutesOfDay(text) == minutes)
    }

    @Test func anUnreadableTimeSchedulesNothing() {
        #expect(plan([routine(time: "soon")]).isEmpty)
    }
}
