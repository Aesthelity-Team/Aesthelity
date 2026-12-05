//
//  JournalEntry.swift
//  Aesthelity
//
//  One skin journal observation (#43). A person keeps at most one entry per calendar day.
//

import Foundation

/// One calendar day, written like "2026-12-03".
/// Text in this form sorts the same way the dates do, and its first seven characters
/// ("2026-12") name the month an entry is grouped under when it is saved to the account.
struct JournalDay: Hashable, Comparable, Codable, Sendable {
    let key: String

    /// Nil unless `key` is a real date written as YYYY-MM-DD.
    init?(key: String) {
        guard Self.isValid(key) else { return nil }
        self.key = key
    }

    /// The day `date` falls on in `calendar`'s time zone, so an observation made at 11 PM stays
    /// on the day the person saw it.
    init(_ date: Date, calendar: Calendar = .current) {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = gregorian.dateComponents([.year, .month, .day], from: date)
        key = String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
    }

    /// "2026-12" for 3 December 2026.
    var monthKey: String { String(key.prefix(7)) }

    /// Noon on this day in `calendar`'s time zone (noon keeps clock changes from moving the day).
    func date(calendar: Calendar = .current) -> Date? {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return gregorian.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    static func < (lhs: JournalDay, rhs: JournalDay) -> Bool { lhs.key < rhs.key }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        guard Self.isValid(value) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Not a YYYY-MM-DD day"))
        }
        key = value
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(key)
    }

    private static func isValid(_ key: String) -> Bool {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy { $0 >= "0" && $0 <= "9" } }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              year >= 1900 else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else { return false }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        return back.year == year && back.month == month && back.day == day
    }
}

/// A product an entry mentions: which product it is, plus its name as it was when the entry was
/// written, so the entry still reads correctly if the product is later removed.
struct JournalProduct: Hashable, Codable {
    let reference: RoutineProductReference
    let name: String
}

struct JournalEntry: Identifiable, Equatable, Codable {
    static let maximumNotesLength = 500
    static let maximumOtherMoodLength = 100
    /// Two current routines of at most eight steps each.
    static let maximumProducts = 16
    /// Longer product names are shortened when saved, which keeps a month's account copy small.
    static let maximumProductNameLength = 60

    var day: JournalDay
    /// How the skin felt, from the journal's mood pills (Calm, Glowy, Dry...). More than one can apply.
    var moods: Set<SkinMood>
    /// A mood that is not in the list ("Other"), described in the person's own words. Empty when unused.
    var otherMood: String
    var products: [JournalProduct]
    var notes: String

    var id: String { day.key }

    init(
        day: JournalDay,
        moods: Set<SkinMood> = [],
        otherMood: String = "",
        products: [JournalProduct] = [],
        notes: String = ""
    ) {
        self.day = day
        self.moods = moods
        self.otherMood = otherMood
        self.products = products
        self.notes = notes
    }

    /// Surrounding spaces removed and each product listed once.
    func normalized() -> JournalEntry {
        var seen = Set<RoutineProductReference>()
        let uniqueProducts = products.filter { seen.insert($0.reference).inserted }
            .map { JournalProduct(reference: $0.reference, name: String($0.name.prefix(Self.maximumProductNameLength))) }
        return JournalEntry(
            day: day,
            moods: moods,
            otherMood: otherMood.trimmingCharacters(in: .whitespacesAndNewlines),
            products: uniqueProducts,
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// Problems that stop an entry from being saved, in plain words. Empty when it is fine.
    var validationErrors: [String] {
        let entry = normalized()
        var errors: [String] = []
        if entry.moods.isEmpty && entry.otherMood.isEmpty && entry.notes.isEmpty && entry.products.isEmpty {
            errors.append("Choose a skin mood, write a note, or add a product before saving.")
        }
        if entry.notes.count > Self.maximumNotesLength {
            errors.append("Notes can be at most \(Self.maximumNotesLength) characters.")
        }
        if entry.otherMood.count > Self.maximumOtherMoodLength {
            errors.append("Describe the mood in at most \(Self.maximumOtherMoodLength) characters.")
        }
        if entry.products.count > Self.maximumProducts {
            errors.append("Choose at most \(Self.maximumProducts) products.")
        }
        return errors
    }
}

/// The days of one month laid out for the calendar: weeks that start on Sunday, with the
/// neighbouring months' numbers filling the first and last week (they have no `day`, so they can't be tapped).
struct JournalMonthGrid: Equatable {
    struct Cell: Equatable {
        let number: Int
        /// Nil for a day that belongs to the previous or next month.
        let day: JournalDay?
    }

    let year: Int
    let month: Int
    let weeks: [[Cell]]

    /// "2026-12"
    var key: String { String(format: "%04d-%02d", year, month) }

    /// "December 2026"
    var title: String {
        // A calendar with no locale answers "M1" ... "M12", so give it the phone's language.
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = .current
        return "\(calendar.monthSymbols[month - 1]) \(year)"
    }

    /// `month` must be 1 through 12.
    init(year: Int, month: Int) {
        self.year = year
        self.month = month
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let first = calendar.date(from: DateComponents(year: year, month: month, day: 1))!
        let dayCount = calendar.range(of: .day, in: .month, for: first)!.count
        let leading = calendar.component(.weekday, from: first) - 1   // Sunday is 1
        let previous = calendar.date(byAdding: .month, value: -1, to: first)!
        let previousCount = calendar.range(of: .day, in: .month, for: previous)!.count

        var cells: [Cell] = []
        for number in (previousCount - leading + 1)..<(previousCount + 1) {
            cells.append(Cell(number: number, day: nil))
        }
        for number in 1...dayCount {
            cells.append(Cell(number: number, day: JournalDay(key: String(format: "%04d-%02d-%02d", year, month, number))))
        }
        var next = 1
        while cells.count % 7 != 0 {
            cells.append(Cell(number: next, day: nil))
            next += 1
        }
        weeks = stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<($0 + 7)]) }
    }

    /// The month a day falls in.
    init(containing day: JournalDay) {
        let parts = day.key.split(separator: "-").compactMap { Int($0) }
        self.init(year: parts[0], month: parts[1])
    }

    /// The month `months` before (negative) or after this one.
    func shifted(by months: Int) -> JournalMonthGrid {
        let index = year * 12 + (month - 1) + months
        return JournalMonthGrid(year: index / 12, month: index % 12 + 1)
    }
}
