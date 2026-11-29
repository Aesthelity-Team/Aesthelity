import Foundation

/// The fine print of a result, sorted and de-duplicated so it reads as two short lists
/// instead of one long paragraph repeated three ways.
struct AnalysisNotes: Equatable {
    /// Label text the backend had to interpret ("read as a best guess", "from linked sources").
    var labelReads: [String] = []
    /// One line that applies to all of the label reads above.
    var labelNote: String?
    /// What the check does and does not cover.
    var coverage: [String] = []

    var isEmpty: Bool { labelReads.isEmpty && coverage.isEmpty }

    static func make(summary: String?, limitations: [String]) -> AnalysisNotes {
        var notes = AnalysisNotes()
        var seen = Set<String>()
        func addCoverage(_ line: String) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted { notes.coverage.append(trimmed) }
        }

        var hasCount = false
        for sentence in sentences(summary ?? "") {
            let lower = sentence.lowercased()
            if lower.hasPrefix("best guess:") {
                notes.labelReads.append(
                    sentence.replacingOccurrences(of: "Best guess: some label text was unclear, so we read ", with: "Read as a best guess: ")
                )
            } else if lower.hasPrefix("identified from linked sources:") {
                notes.labelReads.append(sentence.replacingOccurrences(of: "Identified from linked sources: ", with: "From linked sources: "))
            } else if lower.hasPrefix("these are guesses") || lower.hasPrefix("these are not verified") || lower.hasPrefix("check the product label") {
                notes.labelNote = "These are not verified records. Check the product label."
            } else if lower.hasPrefix("the assessment is incomplete or includes") || lower.hasPrefix("review the evidence") {
                continue  // generic filler; the result already says whether it is complete
            } else if let count = recognizedCount(sentence) {
                hasCount = true
                addCoverage(count == 1
                    ? "1 ingredient is in the official ingredient list but has no approved rule."
                    : "\(count) ingredients are in the official ingredient list but have no approved rule.")
            } else {
                addCoverage(sentence)
            }
        }
        for limitation in limitations {
            let lower = limitation.lowercased()
            if lower.contains("read as a best guess") || lower.contains("identified from linked sources") {
                continue  // already listed above, with the actual names
            }
            if hasCount, lower.contains("recognized but are not covered") { continue }
            addCoverage(limitation)
        }
        return notes
    }

    private static func sentences(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).joined(separator: " ")
            .split(usingRegex: #"(?<=[.!?])\s+"#)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func recognizedCount(_ sentence: String) -> Int? {
        guard let match = sentence.range(
            of: #"^\d+(?= ingredients? recognized by the full ingredient catalog but not covered by any approved rule)"#,
            options: .regularExpression
        ) else { return nil }
        return Int(sentence[match])
    }
}

private extension String {
    func split(usingRegex pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [self] }
        var parts: [String] = []
        var start = startIndex
        for match in regex.matches(in: self, range: NSRange(startIndex..., in: self)) {
            guard let range = Range(match.range, in: self) else { continue }
            parts.append(String(self[start..<range.lowerBound]))
            start = range.upperBound
        }
        parts.append(String(self[start...]))
        return parts
    }
}
