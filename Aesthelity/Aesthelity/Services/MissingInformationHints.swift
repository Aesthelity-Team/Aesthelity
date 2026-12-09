import Foundation

extension AnalysisResponsePayload {
    /// Plain-language steps the person can take to get a complete check, one line per kind of gap.
    /// Names the missing answer or the product to fix, so nobody has to guess what is needed.
    func missingInformationHints(productNames: [String: String] = [:]) -> [String] {
        var allergyUnknown = false
        var allergyNotMatched = false
        var incompleteLists: [String] = []
        var unmatchedTexts: [String] = []

        for finding in findings where finding.isUnknownOrCoverageGap {
            switch finding.reasonCode ?? finding.reason {
            case "allergy-status-unknown":
                allergyUnknown = true
            case "allergy-id-not-in-canonical-records":
                allergyNotMatched = true
            case "partial-list", "unavailable-list", "empty-ingredient-list":
                incompleteLists += finding.productIDs.map { productNames[$0] ?? "one of your products" }
            case "normalization-uncertain", "normalization-unknown",
                 "canonical-name-not-found", "canonical-name-ambiguous":
                if let text = finding.originalText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                    unmatchedTexts.append(text)
                }
            default:
                break
            }
        }

        var hints: [String] = []
        if allergyUnknown {
            hints.append("You haven't answered the allergy question in your skin profile. Add your allergies, or choose that you have none, so we can check for them.")
        }
        if allergyNotMatched {
            hints.append("One of your recorded allergies couldn't be matched to a verified ingredient. Choose it again in your skin profile.")
        }
        let lists = Self.unique(incompleteLists)
        if !lists.isEmpty {
            hints.append("Add the complete ingredient list for \(lists.joined(separator: ", ")).")
        }
        let texts = Self.unique(unmatchedTexts)
        if !texts.isEmpty {
            let shown = texts.prefix(3).map { "\u{201C}\($0)\u{201D}" }.joined(separator: ", ")
            let more = texts.count > 3 ? " and \(texts.count - 3) more" : ""
            hints.append("Check the spelling of \(shown)\(more) on the product label, or edit the product so we can identify it.")
        }
        // Limited analysis information is not a spelling or list problem; only suggest what can actually help.
        let reasons = Set(knowledgeLimitations.map(\.reason))
        if !reasons.isDisjoint(with: ["provider-unavailable", "rule-check-unavailable"])
            || otherCoverageGaps.contains(where: { $0.ruleID == "coverage.ai-analysis-unavailable" }) {
            hints.append("Some information couldn’t be retrieved this time. Try the analysis again later.")
        }
        if reasons.contains("not-yet-researched") {
            hints.append("Information about some ingredients is still being gathered. Analyze again later to include it.")
        }
        return hints
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }
}
