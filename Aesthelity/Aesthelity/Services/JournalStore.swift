//
//  JournalStore.swift
//  Aesthelity
//
//  Keeps the skin journal on this phone (#43), the same way routines and manual products are kept:
//  one protected file, written atomically, and nothing published until the write succeeds.
//

import Combine
import Foundation

@MainActor
final class JournalStore: ObservableObject {
    nonisolated static let defaultFileURL = URL.applicationSupportDirectory
        .appendingPathComponent("Journal/entries.json")

    /// The journal of this phone, like `RoutineStore.shared`.
    static let shared = JournalStore()

    /// About a year of daily entries.
    static let maximumEntries = 365

    /// Newest day first.
    @Published private(set) var entries: [JournalEntry] = []
    @Published private(set) var loadError: String?
    private let fileURL: URL
    /// Today's date; entries for later days are refused. Replaceable so tests can fix the date.
    private let today: () -> JournalDay

    enum StoreError: Error, Equatable {
        case unsupportedSchemaVersion
        case duplicateDays
        case unreadableExistingStore
        case invalidEntry([String])
        case limitReached
        case futureDay
    }

    private struct Archive: Codable {
        var schemaVersion = 1
        var entries: [JournalEntry]
    }

    init(fileURL: URL = JournalStore.defaultFileURL, today: @escaping () -> JournalDay = { JournalDay(Date()) }) {
        self.fileURL = fileURL
        self.today = today
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let archive = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: fileURL))
            guard archive.schemaVersion == 1 else { throw StoreError.unsupportedSchemaVersion }
            try Self.validate(archive.entries)
            entries = Self.newestFirst(archive.entries)
        } catch {
            loadError = "Your skin journal could not be loaded. The saved file has been preserved."
        }
    }

    /// The entries to save to the account, or nil when this phone's journal file couldn't be read.
    /// Saving nil leaves the account's journal alone, so an unreadable file can't wipe the saved copy.
    var entriesForAccountCopy: [JournalEntry]? {
        loadError == nil ? entries : nil
    }

    /// The entry for one day, if the person wrote one.
    func entry(on day: JournalDay) -> JournalEntry? {
        entries.first { $0.day == day }
    }

    /// Entries in one month ("2026-12"), newest first.
    func entries(inMonth monthKey: String) -> [JournalEntry] {
        entries.filter { $0.day.monthKey == monthKey }
    }

    /// Adds the entry for its day, or replaces that day's entry. Days after today are refused.
    /// Nothing changes if it throws.
    func save(_ entry: JournalEntry) throws {
        guard loadError == nil else { throw StoreError.unreadableExistingStore }
        let errors = entry.validationErrors
        guard errors.isEmpty else { throw StoreError.invalidEntry(errors) }
        guard entry.day <= today() else { throw StoreError.futureDay }
        let cleaned = entry.normalized()
        var updated = entries
        if let index = updated.firstIndex(where: { $0.day == cleaned.day }) {
            updated[index] = cleaned
        } else {
            guard updated.count < Self.maximumEntries else { throw StoreError.limitReached }
            updated.append(cleaned)
        }
        try persist(updated)
    }

    /// Replaces the whole journal, as when reverting to or restoring the account copy.
    /// Nothing changes if it throws.
    func replaceAll(_ newEntries: [JournalEntry]) throws {
        guard loadError == nil else { throw StoreError.unreadableExistingStore }
        let cleaned = newEntries.map { $0.normalized() }
        try Self.validate(cleaned)
        try persist(cleaned)
    }

    /// Removes the entry for one day. Removing a day with no entry changes nothing.
    func delete(day: JournalDay) throws {
        guard loadError == nil else { throw StoreError.unreadableExistingStore }
        try persist(entries.filter { $0.day != day })
    }

    /// Removes the whole journal from this phone, including an unreadable saved file.
    func erase() throws {
        try PersonalDataEraser.removeFile(at: fileURL)
        entries = []
        loadError = nil
    }

    private func persist(_ updated: [JournalEntry]) throws {
        let sorted = Self.newestFirst(updated)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Archive(entries: sorted))
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        entries = sorted
    }

    private static func newestFirst(_ entries: [JournalEntry]) -> [JournalEntry] {
        entries.sorted { $0.day > $1.day }
    }

    private static func validate(_ entries: [JournalEntry]) throws {
        guard Set(entries.map(\.day)).count == entries.count else { throw StoreError.duplicateDays }
        guard entries.count <= maximumEntries else { throw StoreError.limitReached }
        for entry in entries where !entry.validationErrors.isEmpty {
            throw StoreError.invalidEntry(entry.validationErrors)
        }
    }
}
