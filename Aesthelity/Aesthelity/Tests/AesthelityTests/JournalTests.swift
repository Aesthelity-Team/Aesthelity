//
//  JournalTests.swift
//  AesthelityTests
//
//  The skin journal's days and its on-phone storage (#43).
//

import Foundation
import Testing
@testable import Aesthelity

@MainActor
struct JournalTests {
    private let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func withDirectory(_ test: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("JournalTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try test(directory)
    }

    /// A store that thinks it is 31 December 2099, so the dates used below are never "in the future".
    private func withDirectoryAsync(_ test: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("JournalTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await test(directory)
    }

    private func makeStore(_ directory: URL, file: String = "entries.json", today: String = "2099-12-31") -> JournalStore {
        JournalStore(fileURL: directory.appendingPathComponent(file), today: { JournalDay(key: today)! })
    }

    private func day(_ key: String) -> JournalDay {
        JournalDay(key: key)!
    }

    private func entry(_ key: String, notes: String = "Skin felt calm", moods: Set<SkinMood> = []) -> JournalEntry {
        JournalEntry(day: day(key), moods: moods, notes: notes)
    }

    // MARK: Days

    @Test func aDayKeepsTheDateOrderAndNamesItsMonth() {
        #expect(day("2026-11-30") < day("2026-12-01"))
        #expect(day("2026-12-03").monthKey == "2026-12")
    }

    @Test func onlyRealDatesWrittenAsYearMonthDayAreDays() {
        for bad in ["2026-13-01", "2026-02-30", "2026-1-05", "12/03/2026", "2026-+1-05", "", "2026-12-03 "] {
            #expect(JournalDay(key: bad) == nil, "\(bad) should not be a day")
        }
        #expect(JournalDay(key: "2028-02-29") != nil)
        #expect(JournalDay(key: "2027-02-29") == nil)
    }

    @Test func aDateBelongsToTheDayInThePersonsTimeZone() {
        // Thursday 3 December 2026, 03:00 UTC: still the evening of 2 December in Los Angeles.
        let moment = Date(timeIntervalSince1970: 1_796_266_800)
        var losAngeles = Calendar(identifier: .gregorian)
        losAngeles.timeZone = TimeZone(identifier: "America/Los_Angeles")!

        #expect(JournalDay(moment, calendar: utc).key == "2026-12-03")
        #expect(JournalDay(moment, calendar: losAngeles).key == "2026-12-02")
        #expect(day("2026-12-03").date(calendar: utc).map { JournalDay($0, calendar: utc) } == day("2026-12-03"))
    }

    @Test func aDayRoundTripsThroughJSONAndRejectsABadOne() throws {
        let data = try JSONEncoder().encode([day("2026-12-03")])
        #expect(String(decoding: data, as: UTF8.self) == #"["2026-12-03"]"#)
        #expect(try JSONDecoder().decode([JournalDay].self, from: data) == [day("2026-12-03")])
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode([JournalDay].self, from: Data(#"["2026-13-40"]"#.utf8))
        }
    }

    // MARK: Entries

    @Test func anEntryNeedsAMoodOrANoteAndStaysWithinItsLimits() {
        #expect(!JournalEntry(day: day("2026-12-03")).validationErrors.isEmpty)
        #expect(!JournalEntry(day: day("2026-12-03"), notes: "   ").validationErrors.isEmpty)
        #expect(JournalEntry(day: day("2026-12-03"), moods: [.calm, .glowy]).validationErrors.isEmpty)
        #expect(JournalEntry(day: day("2026-12-03"), otherMood: "Peeling").validationErrors.isEmpty)
        #expect(entry("2026-12-03", notes: String(repeating: "a", count: 500)).validationErrors.isEmpty)
        #expect(!entry("2026-12-03", notes: String(repeating: "a", count: 501)).validationErrors.isEmpty)
        #expect(!JournalEntry(day: day("2026-12-03"), otherMood: String(repeating: "b", count: 101)).validationErrors.isEmpty)
    }

    @Test func savingTrimsTheTextAndListsEachProductOnce() throws {
        try withDirectory { directory in
            let store = makeStore(directory)
            let serum = JournalProduct(reference: .catalog("serum-1"), name: "Calming Serum")
            try store.save(JournalEntry(day: day("2026-12-03"), moods: [.dry], otherMood: "  Tight  ",
                                        products: [serum, serum], notes: "  Felt better  "))

            let saved = try #require(store.entry(on: day("2026-12-03")))
            #expect(saved.notes == "Felt better")
            #expect(saved.otherMood == "Tight")
            #expect(saved.products == [serum])
        }
    }

    // MARK: Storage

    @Test func entriesAreKeptNewestFirstAndSurviveReopening() throws {
        try withDirectory { directory in
            let store = makeStore(directory)
            try store.save(entry("2026-12-01"))
            try store.save(entry("2026-12-03"))
            try store.save(entry("2026-12-02"))

            #expect(store.entries.map(\.id) == ["2026-12-03", "2026-12-02", "2026-12-01"])
            #expect(makeStore(directory).entries == store.entries)
        }
    }

    @Test func savingTheSameDayReplacesItsEntry() throws {
        try withDirectory { directory in
            let store = makeStore(directory)
            try store.save(entry("2026-12-03", notes: "First"))
            try store.save(entry("2026-12-03", notes: "Second"))

            #expect(store.entries.count == 1)
            #expect(store.entry(on: day("2026-12-03"))?.notes == "Second")
        }
    }

    @Test func deletingRemovesOnlyThatDay() throws {
        try withDirectory { directory in
            let store = makeStore(directory)
            try store.save(entry("2026-12-02"))
            try store.save(entry("2026-12-03"))

            try store.delete(day: day("2026-12-03"))
            try store.delete(day: day("2026-12-25"))   // nothing there: no change, no error

            #expect(store.entries.map(\.id) == ["2026-12-02"])
            #expect(makeStore(directory).entries.map(\.id) == ["2026-12-02"])
        }
    }

    @Test func anInvalidEntryIsRefusedAndNothingChanges() throws {
        try withDirectory { directory in
            let store = makeStore(directory)
            try store.save(entry("2026-12-02"))

            #expect(throws: JournalStore.StoreError.self) {
                try store.save(JournalEntry(day: day("2026-12-03")))
            }
            #expect(store.entries.map(\.id) == ["2026-12-02"])
        }
    }

    @Test func aYearIsTheLimitForNewDaysButEditingStillWorks() throws {
        try withDirectory { directory in
            let store = makeStore(directory)
            let start = try #require(day("2025-01-01").date(calendar: utc))
            for offset in 0..<JournalStore.maximumEntries {
                let date = try #require(utc.date(byAdding: .day, value: offset, to: start))
                try store.save(JournalEntry(day: JournalDay(date, calendar: utc), notes: "Day \(offset)"))
            }
            #expect(store.entries.count == JournalStore.maximumEntries)

            #expect(throws: JournalStore.StoreError.limitReached) {
                try store.save(entry("2030-01-01"))
            }
            try store.save(entry("2025-01-01", notes: "Edited"))
            #expect(store.entry(on: day("2025-01-01"))?.notes == "Edited")
            #expect(store.entries.count == JournalStore.maximumEntries)
        }
    }

    @Test func aDayAfterTodayIsRefusedButTodayAndEarlierAreFine() throws {
        try withDirectory { directory in
            let store = makeStore(directory, today: "2026-12-03")
            try store.save(entry("2026-12-03"))
            try store.save(entry("2026-12-02"))

            #expect(throws: JournalStore.StoreError.futureDay) {
                try store.save(entry("2026-12-04"))
            }
            #expect(store.entries.map(\.id) == ["2026-12-03", "2026-12-02"])
        }
    }

    @Test func entriesInAMonthAreGroupedForTheAccountCopy() throws {
        try withDirectory { directory in
            let store = makeStore(directory)
            try store.save(entry("2026-11-30"))
            try store.save(entry("2026-12-01"))
            try store.save(entry("2026-12-15"))

            #expect(store.entries(inMonth: "2026-12").map(\.id) == ["2026-12-15", "2026-12-01"])
            #expect(store.entries(inMonth: "2026-11").map(\.id) == ["2026-11-30"])
            #expect(store.entries(inMonth: "2027-01").isEmpty)
        }
    }

    @Test func anUnreadableFileIsKeptAndBlocksSavingUntilItIsErased() throws {
        try withDirectory { directory in
            let file = directory.appendingPathComponent("entries.json")
            try Data("not json".utf8).write(to: file)
            let store = makeStore(directory)

            #expect(store.loadError != nil)
            #expect(throws: JournalStore.StoreError.unreadableExistingStore) {
                try store.save(entry("2026-12-03"))
            }
            #expect(try Data(contentsOf: file) == Data("not json".utf8))

            try store.erase()
            #expect(store.loadError == nil)
            try store.save(entry("2026-12-03"))
            #expect(store.entries.count == 1)
        }
    }

    @Test func aNewerFormatOrRepeatedDaysAreNotLoaded() throws {
        try withDirectory { directory in
            let newer = directory.appendingPathComponent("newer.json")
            try Data(#"{"schemaVersion":2,"entries":[]}"#.utf8).write(to: newer)
            #expect(makeStore(directory, file: "newer.json").loadError != nil)

            let first = try JSONEncoder().encode(entry("2026-12-03"))
            let repeated = directory.appendingPathComponent("repeated.json")
            let json = #"{"schemaVersion":1,"entries":["# + String(decoding: first, as: UTF8.self)
                + "," + String(decoding: first, as: UTF8.self) + "]}"
            try Data(json.utf8).write(to: repeated)
            #expect(makeStore(directory, file: "repeated.json").loadError != nil)
        }
    }

    @Test func erasingRemovesTheFileAndTheEntries() throws {
        try withDirectory { directory in
            let file = directory.appendingPathComponent("entries.json")
            let store = makeStore(directory)
            try store.save(entry("2026-12-03"))

            try store.erase()

            #expect(store.entries.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
    }

    // MARK: Account copy

    private let identity = AccountIdentity(uid: "alice", session: "session-one")

    private func fakeAccount(_ server: FakeAccountServer) throws -> AccountDataAPI {
        try AccountDataAPI(baseURL: URL(string: "https://api.example.com")!, identity: identity,
                           currentIdentity: { identity }, token: { "valid-token" }, transport: { request in
            func reply(_ body: Data, _ status: Int = 200) -> (Data, URLResponse) {
                (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
            let parts = (request.url?.path ?? "").split(separator: "/").map(String.init)  // api v1 users alice kind [id]
            guard parts.count >= 5 else { return reply(Data("{}".utf8), 404) }
            let kind = parts[4]
            if parts.count == 5 {
                let ids = server.records.keys.filter { $0.hasPrefix(kind + "/") }.map { String($0.dropFirst(kind.count + 1)) }.sorted()
                let list = ids.map { #"{"id":"\#($0)","ownerUID":"alice"}"# }.joined(separator: ",")
                return reply(Data(#"{"contractVersion":1,"records":[\#(list)]}"#.utf8))
            }
            let id = parts[5]
            let key = kind + "/" + id
            func record(_ data: Data) -> Data {
                Data(#"{"contractVersion":1,"record":{"id":"\#(id)","ownerUID":"alice","data":"#.utf8) + data + Data("}}".utf8)
            }
            switch request.httpMethod {
            case "PUT":
                let body = try #require(request.httpBody)
                let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
                let data = try JSONSerialization.data(withJSONObject: #require(object["data"]))
                server.records[key] = data
                return reply(record(data))
            case "DELETE":
                guard server.records.removeValue(forKey: key) != nil else { return reply(Data("{}".utf8), 404) }
                return reply(Data(#"{"contractVersion":1,"deleted":true,"id":"\#(id)"}"#.utf8))
            default:
                guard let data = server.records[key] else { return reply(Data("{}".utf8), 404) }
                return reply(record(data))
            }
        })
    }

    private func savedJournalMonth(_ server: FakeAccountServer, _ month: String) throws -> JournalMonthDocument {
        try JSONDecoder().decode(JournalMonthDocument.self, from: #require(server.records["journal/" + month]))
    }

    @Test func savingToTheAccountWritesOneDocumentPerMonthAndDropsMonthsThatAreGone() async throws {
        let server = FakeAccountServer()
        server.records["journal/2026-10"] = Data("{}".utf8)   // a month with no entries on the phone any more
        let api = try fakeAccount(server)

        try await AccountBackup.saveAll(
            profile: SkinProfile(), routines: [], products: [], analyses: [],
            journal: [entry("2026-11-30"), entry("2026-12-01"), entry("2026-12-03")], using: api)

        #expect(server.journalKeys == ["journal/2026-11", "journal/2026-12"])
        #expect(try savedJournalMonth(server, "2026-12").entries.map(\.id) == ["2026-12-03", "2026-12-01"])
        #expect(try savedJournalMonth(server, "2026-11").entries.map(\.id) == ["2026-11-30"])
    }

    @Test func savingWithoutAJournalLeavesTheAccountsJournalAlone() async throws {
        let server = FakeAccountServer()
        server.records["journal/2026-10"] = Data("{}".utf8)
        let api = try fakeAccount(server)

        try await AccountBackup.saveAll(profile: SkinProfile(), routines: [], products: [], analyses: [], using: api)
        #expect(server.journalKeys == ["journal/2026-10"])

        // An empty journal is different: it makes the account match the phone.
        try await AccountBackup.saveAll(profile: SkinProfile(), routines: [], products: [], analyses: [], journal: [], using: api)
        #expect(server.journalKeys.isEmpty)
    }

    @Test func theSavedJournalComesBackNewestFirstAndRevertReplacesThePhone() async throws {
        try await withDirectoryAsync { directory in
            let server = FakeAccountServer()
            let api = try fakeAccount(server)
            try await AccountBackup.saveAll(
                profile: SkinProfile(), routines: [], products: [], analyses: [],
                journal: [entry("2026-11-30", notes: "Saved"), entry("2026-12-03", notes: "Saved")], using: api)

            let fetched = try #require(try await AccountBackup.fetchJournal(using: api))
            #expect(fetched.map(\.id) == ["2026-12-03", "2026-11-30"])

            let store = makeStore(directory)
            try store.save(entry("2026-12-02", notes: "Only on this phone"))
            let copy = try await AccountBackup.fetchSavedCopy(using: api, includeJournal: true)
            #expect(copy.journal?.map(\.id) == ["2026-12-03", "2026-11-30"])

            try AccountBackup.apply(copy, profile: SkinProfileStore(fileURL: directory.appendingPathComponent("profile.json")),
                                    routines: RoutineStore(fileURL: directory.appendingPathComponent("routines.json")),
                                    journal: store, expecting: identity, currentIdentity: { identity })
            #expect(store.entries.map(\.id) == ["2026-12-03", "2026-11-30"])
        }
    }

    @Test func nothingSavedMeansNoJournalToRestore() async throws {
        let api = try fakeAccount(FakeAccountServer())
        #expect(try await AccountBackup.fetchJournal(using: api) == nil)
    }

    @Test func aDamagedSavedMonthIsRejectedSoItNeverReplacesThePhone() async throws {
        let server = FakeAccountServer()
        // December's document holds a November entry.
        let wrong = JournalMonthDocument(month: "2026-12", entries: [entry("2026-11-30")])
        server.records["journal/2026-12"] = try JSONEncoder().encode(wrong)
        let api = try fakeAccount(server)

        await #expect(throws: (any Error).self) { try await AccountBackup.fetchJournal(using: api) }
    }

    @Test func deletingTheAccountCopyAlsoRemovesTheSavedJournal() async throws {
        let server = FakeAccountServer()
        let suite = "JournalTests.delete.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let api = try fakeAccount(server)
        try await AccountBackup.saveAll(profile: SkinProfile(), routines: [], products: [], analyses: [],
                                        journal: [entry("2026-11-30"), entry("2026-12-03")], using: api)
        #expect(server.journalKeys.count == 2)

        try await AccountBackup.deleteSavedCopy(using: api, status: AccountBackupStatus(defaults: defaults))

        #expect(server.records.isEmpty)
    }

    @Test func aMonthIsCheckedBeforeItIsSaved() {
        let good = JournalMonthDocument(month: "2026-12", entries: [entry("2026-12-03")])
        #expect((try? AccountDataValidation.journal(good)) != nil)
        for bad in [JournalMonthDocument(month: "2026-12", entries: []),
                    JournalMonthDocument(month: "2026-13", entries: [entry("2026-12-03")]),
                    JournalMonthDocument(month: "2026-12", entries: [entry("2026-11-30")]),
                    JournalMonthDocument(month: "2026-12", entries: [entry("2026-12-03"), entry("2026-12-03")]),
                    JournalMonthDocument(month: "2026-12", entries: [JournalEntry(day: day("2026-12-03"))]),
                    JournalMonthDocument(schemaVersion: 2, month: "2026-12", entries: [entry("2026-12-03")])] {
            #expect((try? AccountDataValidation.journal(bad)) == nil)
        }
    }

    @Test func replacingTheJournalIsCheckedAndLeavesItAloneWhenRefused() throws {
        try withDirectory { directory in
            let store = makeStore(directory)
            try store.save(entry("2026-12-02", notes: "Mine"))

            #expect(throws: JournalStore.StoreError.duplicateDays) {
                try store.replaceAll([entry("2026-12-01"), entry("2026-12-01")])
            }
            #expect(store.entries.map(\.id) == ["2026-12-02"])

            try store.replaceAll([entry("2026-11-30"), entry("2026-12-01")])
            #expect(store.entries.map(\.id) == ["2026-12-01", "2026-11-30"])
            #expect(makeStore(directory).entries.map(\.id) == ["2026-12-01", "2026-11-30"])
        }
    }

    @Test func anUnreadableJournalIsNeverSavedToTheAccountAsEmpty() throws {
        try withDirectory { directory in
            try Data("not json".utf8).write(to: directory.appendingPathComponent("entries.json"))
            #expect(makeStore(directory).entriesForAccountCopy == nil)
            #expect(makeStore(directory, file: "fresh.json").entriesForAccountCopy == [])
        }
    }

    @Test func longProductNamesAreShortenedSoAMonthStaysSmall() {
        let long = JournalProduct(reference: .catalog("p1"), name: String(repeating: "n", count: 200))
        let saved = JournalEntry(day: day("2026-12-03"), moods: [.calm], products: [long]).normalized()
        #expect(saved.products.first?.name.count == JournalEntry.maximumProductNameLength)
    }

    // MARK: Calendar and screens

    @Test func aMonthIsLaidOutInWeeksStartingOnSunday() {
        let december = JournalMonthGrid(year: 2026, month: 12)
        #expect(december.key == "2026-12")
        #expect(december.weeks.count == 5)
        #expect(december.weeks.allSatisfy { $0.count == 7 })
        // 1 December 2026 is a Tuesday: Sunday and Monday show the end of November.
        #expect(december.weeks[0].map(\.number) == [29, 30, 1, 2, 3, 4, 5])
        #expect(december.weeks[0].map { $0.day?.key } == [nil, nil, "2026-12-01", "2026-12-02", "2026-12-03", "2026-12-04", "2026-12-05"])
        #expect(december.weeks[4].map(\.number) == [27, 28, 29, 30, 31, 1, 2])
        #expect(december.weeks.flatMap { $0 }.compactMap(\.day).count == 31)
    }

    @Test func aMonthThatFillsWholeWeeksNeedsNoPadding() {
        // 1 February 2026 is a Sunday and the month has 28 days.
        let february = JournalMonthGrid(year: 2026, month: 2)
        #expect(february.weeks.count == 4)
        #expect(february.weeks.flatMap { $0 }.allSatisfy { $0.day != nil })
        #expect(JournalMonthGrid(year: 2028, month: 2).weeks.flatMap { $0 }.compactMap(\.day).count == 29)
    }

    @Test func movingBetweenMonthsCrossesTheYear() {
        let january = JournalMonthGrid(year: 2026, month: 1)
        #expect(january.shifted(by: -1).key == "2025-12")
        #expect(january.shifted(by: -1).shifted(by: 1) == january)
        #expect(JournalMonthGrid(year: 2026, month: 12).shifted(by: 1).key == "2027-01")
        #expect(january.shifted(by: -13).key == "2024-12")
        #expect(JournalMonthGrid(containing: day("2026-12-03")).key == "2026-12")
        #expect(january.title == "January 2026")
    }

    @Test func anEntryIsSummarisedByItsMoodsOrItsNote() {
        let moods = JournalEntry(day: day("2026-12-03"), moods: [.glowy, .calm], otherMood: "Tight", notes: "Fine")
        #expect(moods.moodLabels == ["Calm", "Glowy", "Tight"])
        #expect(moods.summary == "Calm · Glowy · Tight")
        #expect(JournalEntry(day: day("2026-12-03"), notes: "Just a note").summary == "Just a note")
        #expect(day("2026-12-03").displayText.contains("3"))
    }

    @Test func theLogFormExplainsWhyASaveWasRefused() {
        #expect(SkinLogView.message(for: JournalStore.StoreError.futureDay).contains("hasn't happened"))
        #expect(SkinLogView.message(for: JournalStore.StoreError.limitReached).contains("365"))
        #expect(SkinLogView.message(for: JournalStore.StoreError.invalidEntry(["Notes are too long."])) == "Notes are too long.")
        #expect(SkinLogView.message(for: JournalStore.StoreError.unreadableExistingStore).contains("couldn't be read"))
    }

    @Test func theJournalScreensKeepTheirNavigationCallbacks() throws {
        try withDirectory { directory in
            let store = makeStore(directory)
            var openedJournal = false
            var cameBack = false
            let calendar = SkinCalendarView(store: store, backTitle: "Journal", showsTabBar: true,
                                            onOpenJournal: { openedJournal = true })
            #expect(calendar.backTitle == "Journal")
            #expect(calendar.showsTabBar)
            calendar.onOpenJournal?()
            #expect(openedJournal)

            let journal = SkinJournalView(store: store, backTitle: "Home", onBack: { cameBack = true })
            #expect(journal.backTitle == "Home")
            #expect(!journal.showsTabBar)
            journal.onBack?()
            #expect(cameBack)

            let log = SkinLogView(store: store, day: day("2026-12-03"), backTitle: "Calendar")
            #expect(log.day == day("2026-12-03"))
        }
    }
}
/// A tiny stand-in for the account server that keeps saved records in memory, keyed "kind/id".
private final class FakeAccountServer: @unchecked Sendable {
    var records: [String: Data] = [:]
    var journalKeys: [String] { records.keys.filter { $0.hasPrefix("journal/") }.sorted() }
}
