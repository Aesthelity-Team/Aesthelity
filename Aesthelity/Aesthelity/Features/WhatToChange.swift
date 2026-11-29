import Foundation

/// Where a claim comes from, named so the reader can judge it ("American Academy of Dermatology · medical society").
struct SourceCredit: Equatable {
    let name: String
    let kind: String?
    let url: URL?

    var label: String { kind.map { "\(name) · \($0)" } ?? name }
}

enum SourceCredibility {
    /// Known sites, named in full with what kind of source they are. Anything else falls back
    /// to the publisher the finding gave, plus ".gov" or ".edu" when the address says so.
    private static let known: [(suffix: String, name: String, kind: String)] = [
        ("pubmed.ncbi.nlm.nih.gov", "PubMed, U.S. National Library of Medicine", "government database"),
        ("ncbi.nlm.nih.gov", "U.S. National Library of Medicine", "government database"),
        ("nih.gov", "U.S. National Institutes of Health", "government"),
        ("fda.gov", "U.S. Food and Drug Administration", "government"),
        ("ec.europa.eu", "European Commission", "government"),
        ("europa.eu", "European Union, official publication", "government"),
        ("aad.org", "American Academy of Dermatology", "medical society"),
        ("dermnetnz.org", "DermNet NZ", "dermatology reference"),
        ("cir-safety.org", "Cosmetic Ingredient Review", "expert review panel"),
        ("mayoclinic.org", "Mayo Clinic", "medical center"),
        ("clevelandclinic.org", "Cleveland Clinic", "medical center"),
        ("health.harvard.edu", "Harvard Health Publishing", "medical school publisher"),
        ("cosmeticsinfo.org", "CosmeticsInfo.org", "industry reference"),
        ("incidecoder.com", "INCIDecoder", "ingredient reference site, not medical"),
        ("ewg.org", "Environmental Working Group", "advocacy nonprofit"),
    ]

    static func credit(for source: AnalysisEvidencePayload.Source) -> SourceCredit {
        let url = URL(string: source.url).flatMap { $0.scheme == "https" ? $0 : nil }
        let host = (url?.host ?? "").lowercased().replacingOccurrences(of: "www.", with: "")
        if let match = known.first(where: { host == $0.suffix || host.hasSuffix("." + $0.suffix) }) {
            return SourceCredit(name: match.name, kind: match.kind, url: url)
        }
        let name = source.publisher.trimmingCharacters(in: .whitespaces).isEmpty ? (host.isEmpty ? source.title : host) : source.publisher
        let kind = host.hasSuffix(".gov") ? "government" : (host.hasSuffix(".edu") ? "university" : nil)
        return SourceCredit(name: name, kind: kind, url: url)
    }
}

/// One finding in the same layout everywhere: short bold headline, what to try, why it matters, source, products.
/// Built only from findings the rules and the research already produced. It never adds a
/// finding, changes a color, or calls a routine safe.
struct WhatToChangeCard: Equatable, Identifiable {
    let id: String
    let outcome: AnalysisFindingOutcome
    let headline: String
    let why: String
    let action: String
    let productIDs: [String]
    let sources: [SourceCredit]
    /// "AI-researched" or "Approved rule", so people know what kind of finding this is.
    let origin: String
    /// Quotes from the sources and the finding's own limits. Shown in the full details only.
    let evidenceNotes: [String]

    var isRed: Bool { outcome == .conflict || outcome == .allergen }
}

enum WhatToChange {
    /// Cards at the top of the result. The rest stay in the full details.
    static let maxCards = 3
    static let maxHeadline = 80

    /// Used when a finding carries no suggestion of its own (approved rules do not). Kept short on purpose.
    static func defaultAction(for outcome: AnalysisFindingOutcome) -> String {
        switch outcome {
        case .allergen: return "Consider skipping the product that contains it."
        case .conflict: return "Consider using them at different times or on different days."
        case .caution, .unknown: return "Consider adding it slowly and watching how your skin responds."
        }
    }

    /// Every supported finding as a card, red first, then orange, higher severity first, no duplicates.
    /// `names` maps product IDs to product names so no ID ever reaches the reader.
    static func allCards(from findings: [AnalysisFindingPayload], names: [String: String] = [:]) -> [WhatToChangeCard] {
        let ranked = findings.enumerated().compactMap { index, finding -> (Int, AnalysisFindingOutcome, Int, AnalysisFindingPayload)? in
            guard case .known(let outcome) = finding.outcome, outcome != .unknown else { return nil }
            return (index, outcome, severityRank(finding), finding)
        }
        .sorted { lhs, rhs in
            let (l, r) = (colorRank(lhs.1), colorRank(rhs.1))
            if l != r { return l < r }
            if lhs.2 != rhs.2 { return lhs.2 < rhs.2 }
            return lhs.0 < rhs.0
        }
        var seen = Set<String>()
        var cards: [WhatToChangeCard] = []
        for (index, outcome, _, finding) in ranked {
            let headline = headlineText(for: finding, outcome: outcome, names: names)
            let why = FindingWording.clean(whyText(for: finding), names: names)
            guard seen.insert("\(colorRank(outcome))|\(headline.lowercased())|\(why.lowercased())").inserted else { continue }
            let suggestion = finding.action?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let evidence = finding.evidence ?? []
            cards.append(WhatToChangeCard(
                id: finding.findingID ?? "finding-\(index)",
                outcome: outcome,
                headline: headline,
                why: why,
                action: suggestion.isEmpty ? defaultAction(for: outcome) : suggestion,
                productIDs: finding.productIDs,
                sources: evidence.map { SourceCredibility.credit(for: $0.source) },
                origin: isResearch(finding) ? "AI-researched" : (finding.ruleStatus == .known(.aiAssisted) ? "Approved reference" : "Approved rule"),
                evidenceNotes: evidence.map { "“\($0.claim)”" } + finding.limitations.filter { limit in
                    !evidence.contains { $0.claim.lowercased().contains(limit.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))) }
                }
            ))
        }
        return cards
    }

    /// (cards shown at the top, how many more are listed in the full details).
    static func topCards(from findings: [AnalysisFindingPayload], names: [String: String] = [:]) -> (cards: [WhatToChangeCard], more: Int) {
        let all = allCards(from: findings, names: names)
        return (Array(all.prefix(maxCards)), max(0, all.count - maxCards))
    }

    /// One plain sentence that sums the result up, so the reader knows how much needs attention.
    static func verdict(for response: AnalysisResponsePayload) -> String {
        let all = allCards(from: response.findings)
        let red = all.filter(\.isRed).count
        let orange = all.count - red
        func things(_ n: Int) -> String { n == 1 ? "1 thing" : "\(n) things" }
        switch (red, orange) {
        case (0, 0):
            return response.showsNoFindings ? AnalysisResponsePayload.noFindingsTitle : AnalysisResponsePayload.incompleteTitle
        case (_, 0): return "\(things(red)) to change first"
        case (0, _): return "\(things(orange)) to keep an eye on"
        default: return "\(things(red)) to change first, \(orange) to keep an eye on"
        }
    }

    /// One line about the skin type. Nothing is said when no skin type is recorded.
    static func skinLine(skinType: String?, findings: [AnalysisFindingPayload]) -> String? {
        guard let type = skinType?.trimmingCharacters(in: .whitespaces).lowercased(), !type.isEmpty else { return nil }
        let related = findings.filter { $0.ruleID == "research.skin-fit" && $0.isSupported }.count
        if related == 0 { return "For your \(type) skin, nothing specific stood out in what we checked." }
        return related == 1
            ? "For your \(type) skin, 1 thing is worth a look."
            : "For your \(type) skin, \(related) things are worth a look."
    }

    /// Ingredients the analysis flagged, so only those get a skin sentence in the ingredient list.
    static func flaggedIngredients(in findings: [AnalysisFindingPayload]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for finding in findings where finding.isSupported {
            var values = finding.ingredientIDs
            if let text = finding.originalText {
                values += text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            }
            for value in values where !value.isEmpty && value.count <= 200 && seen.insert(value.lowercased()).inserted {
                result.append(value)
            }
        }
        return Array(result.prefix(60))
    }

    // MARK: - Wording

    private static func colorRank(_ outcome: AnalysisFindingOutcome) -> Int {
        outcome == .caution ? 1 : 0
    }

    private static func severityRank(_ finding: AnalysisFindingPayload) -> Int {
        guard let severity = finding.severity, case .known(let value) = severity else { return 2 }
        switch value {
        case .high: return 0
        case .moderate: return 1
        case .low: return 2
        }
    }

    private static func ingredientNames(_ finding: AnalysisFindingPayload) -> [String] {
        finding.ingredientLabel
            .components(separatedBy: CharacterSet(charactersIn: ",·"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Findings written by the research agent, as opposed to the rules analysis (which is also model-worded).
    private static func isResearch(_ finding: AnalysisFindingPayload) -> Bool {
        finding.ruleID.hasPrefix("research.")
    }

    /// "Anise and clove" / "A, B and 2 more": the ingredients a finding is about, in words.
    private static func ingredientPhrase(_ ingredients: [String]) -> String {
        switch ingredients.count {
        case 0: return ""
        case 1: return ingredients[0]
        case 2: return "\(ingredients[0]) and \(ingredients[1])"
        default: return "\(ingredients[0]), \(ingredients[1]) and \(ingredients.count - 2) more"
        }
    }

    private static func productPhrase(_ finding: AnalysisFindingPayload, names: [String: String]) -> String {
        switch finding.productIDs.count {
        case 0: return "your routine"
        case 1: return names[finding.productIDs[0]] ?? "one of your products"
        case 2: return "both products"
        default: return "\(finding.productIDs.count) of your products"
        }
    }

    /// The main idea as one complete, specific sentence. The detail goes in "Why it matters", not in bold.
    /// Built from the finding's facts (ingredients, products, outcome), never from a cut-off explanation.
    private static func headlineText(for finding: AnalysisFindingPayload, outcome: AnalysisFindingOutcome, names: [String: String]) -> String {
        if isResearch(finding), !finding.reason.isEmpty {
            return shorten(finding.reason)  // the researcher writes this as a short complete sentence
        }
        let ingredients = ingredientNames(finding)
        let list = ingredientPhrase(ingredients)
        let products = productPhrase(finding, names: names)
        switch outcome {
        case .allergen:
            return list.isEmpty
                ? "An ingredient you recorded as an allergy appears in \(products)"
                : "You recorded \(list) as an allergy and it appears in \(products)"
        case .conflict:
            return ingredients.count >= 2 ? "\(list) in your routine may work against each other"
                : list.isEmpty ? "Some products in your routine may work against each other"
                : "\(list) may not combine well with other products in your routine"
        case .caution, .unknown:
            return ingredients.count >= 2 ? "\(list) may need extra care when used together"
                : list.isEmpty ? "Part of your routine may need extra care"
                : "\(list) may need extra care in your routine"
        }
    }

    private static func whyText(for finding: AnalysisFindingPayload) -> String {
        var text = finding.explanation.trimmingCharacters(in: .whitespacesAndNewlines)
        if isResearch(finding), !finding.reason.isEmpty, text.hasPrefix(finding.reason) {
            text = String(text.dropFirst(finding.reason.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
            if !text.isEmpty, !".!?".contains(text.last!) { text += "." }
        }
        return text
    }

    private static func firstSentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.range(of: #"(?<=[.!?])\s"#, options: .regularExpression)
            .map { String(trimmed[..<$0.lowerBound]) } ?? trimmed
    }

    private static func shorten(_ text: String, limit: Int = maxHeadline) -> String {
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        guard trimmed.count > limit else { return trimmed }
        let cut = String(trimmed.prefix(limit))
        let atWord = cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? cut
        return atWord + "…"
    }
}

/// Cleans the wording of model-written explanations for the reader. Never changes what a finding says.
enum FindingWording {
    private static let sourcePhrase = try! NSRegularExpression(
        pattern: #"(?:^|(?<=[.!?]\s))(?:according to\s+)?(?:the|these|this)\s+(?:verified|approved|cited|supplied|available|referenced)\s+(?:source|reference|study|evidence|record)s?\s*(?:(?:states?|says?|notes?|reports?|indicates?|shows?|describes?|suggests?)\s+(?:that\s+)?|,\s*)"#,
        options: [.caseInsensitive]
    )

    /// Product names instead of product IDs, and no "The verified source states that" openers
    /// (the named source is shown on its own line instead).
    static func clean(_ text: String, names: [String: String]) -> String {
        var result = text
        for (id, name) in names.sorted(by: { $0.key.count > $1.key.count }) where !id.isEmpty {
            let pattern = "(?<![A-Za-z0-9_-])" + NSRegularExpression.escapedPattern(for: id) + "(?![A-Za-z0-9_-])"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            result = regex.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result),
                withTemplate: NSRegularExpression.escapedTemplate(for: name))
        }
        let matches = sourcePhrase.matches(in: result, range: NSRange(result.startIndex..., in: result))
        for match in matches.reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            result.replaceSubrange(range, with: "")
            if range.lowerBound < result.endIndex {
                let next = result[range.lowerBound]
                result.replaceSubrange(range.lowerBound...range.lowerBound, with: String(next).uppercased())
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
