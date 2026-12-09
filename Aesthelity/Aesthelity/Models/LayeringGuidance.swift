import Foundation

struct LayeringGuidance {
    struct Step: Identifiable {
        let id: UUID
        let name: String
        let explanation: String
        var isInferred: Bool = false
    }

    let steps: [Step]
    let isIncomplete: Bool
    let cautions: [String]
    var hasInferredPlacements: Bool { steps.contains { $0.isInferred } }

    static let sourceURL = URL(string: "https://www.aad.org/public/everyday-care/skin-care-basics/care/apply-skin-care-certain-order")
    static let tonerSourceURL = URL(string: "https://health.clevelandclinic.org/what-does-toner-do")
    private static let unknownOrderExplanation = "More product-type or usage information is needed to suggest a position."
    static let disclaimer = "General guidance only. Follow product directions and your clinician’s advice. Application order does not establish compatibility or guarantee safety."

    private enum Stage: Int {
        case cleanse, tone, treatment, moisturize, sunscreen

        var explanation: String {
            switch self {
            case .cleanse: return "Cleansing comes before leave-on products."
            case .tone: return "A toner can generally follow cleansing and precede leave-on treatments. This position is provisional; follow its directions."
            case .treatment: return "Serums and treatments generally follow cleansing and precede moisturizer. Follow the label for product-specific directions."
            case .moisturize: return "Moisturizer generally follows leave-on treatments."
            case .sunscreen: return "For daytime use, apply sunscreen after moisturizer and follow its label."
            }
        }
    }

    static func evaluate(_ inputs: [RoutineStepItem], period: RoutinePeriod) -> Self {
        let rows = inputs.enumerated().map { index, step -> (Int, RoutineStepItem, Stage?, Bool) in
            // Basic category guidance does not require a complete ingredient list.
            // Ingredient compatibility is assessed separately by routine analysis.
            let stage: Stage?
            switch step.product?.category {
            case .cleanser: stage = .cleanse
            case .toner: stage = .tone
            case .serum, .treatment: stage = .treatment
            case .moisturizer: stage = .moisturize
            case .sunscreen: stage = period == .am ? .sunscreen : nil
            default: stage = nil
            }
            // Explicit supported metadata takes precedence over marketing names.
            // Unsupported usage types remain unplaced; their directions are needed.
            if let stage { return (index, step, stage, stage == .tone) }
            // A mist may explicitly identify itself as sunscreen; otherwise its
            // application stage is too broad to determine from that category alone.
            if let category = step.product?.category, category != .mist { return (index, step, nil, false) }
            let inferred = inferredStage(from: step.product?.name ?? step.title, period: period)
            return (index, step, inferred, inferred != nil)
        }
        let incomplete = rows.isEmpty || rows.contains { $0.2 == nil }
        let treatmentCount = rows.filter { $0.2 == .treatment }.count
        let repeatedStage = Dictionary(grouping: rows.compactMap { $0.2 }, by: { $0 })
            .values.contains { $0.count > 1 }
        var cautions: [String] = []
        if treatmentCount > 1 {
            cautions.append("Your saved order is retained between serums and treatments. Follow product-specific directions; this suggestion does not assess their combined use.")
        }
        if repeatedStage {
            cautions.append("Products in the same application stage retain your saved order; no preferred order within that stage is implied.")
        }
        // Sort only supported products into their available slots. Unknown products
        // retain their saved slots; their position relative to known products is unassessed.
        let knownRows = rows.filter { $0.2 != nil }.sorted {
            let left = $0.2?.rawValue ?? 0
            let right = $1.2?.rawValue ?? 0
            return left == right ? $0.0 < $1.0 : left < right
        }
        var knownIterator = knownRows.makeIterator()
        let ordered = rows.map { row in
            row.2 == nil ? row : knownIterator.next() ?? row
        }
        return Self(
            steps: ordered.map { _, step, stage, inferred in
                Step(id: step.id, name: step.title,
                     explanation: stage.map { (inferred && $0 != .tone ? "Estimated from the product name. " : "") + $0.explanation } ?? unknownOrderExplanation,
                     isInferred: inferred)
            },
            isIncomplete: incomplete,
            cautions: cautions
        )
    }

    private static func inferredStage(from name: String, period: RoutinePeriod) -> Stage? {
        func contains(_ pattern: String) -> Bool {
            name.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        // These names can describe rinse-off or leave-on products or multiple steps.
        // Do not derive a placement from a neighboring product or a lone active name.
        guard !contains(#"\b(?:mask|masque|peel|kit|set|duo|not|without)\b|\b(?:serum|cleanser|toner|moisturizer|moisturiser|sunscreen)[\s-]+free\b"#) else { return nil }
        var candidates: [Stage] = []
        if contains(#"\b(?:cleanser|cleansing|face\s+wash|facial\s+wash)\b"#) { candidates.append(.cleanse) }
        if contains(#"\btoner\b"#) { candidates.append(.tone) }
        if contains(#"\b(?:serum|treatment)\b"#) { candidates.append(.treatment) }
        if contains(#"\b(?:moisturizer|moisturiser|moisturizing\s+(?:cream|lotion)|moisturising\s+(?:cream|lotion))\b"#) { candidates.append(.moisturize) }
        if contains(#"\b(?:sunscreen|sunblock|spf\s*\d+)\b"#) {
            guard period == .am else { return nil }
            // SPF moisturizers occupy the existing daytime sunscreen stage.
            guard !candidates.contains(.cleanse), !candidates.contains(.treatment), !candidates.contains(.tone) else { return nil }
            return .sunscreen
        }
        guard !contains(#"\bmist\b"#) else { return nil }
        return candidates.count == 1 ? candidates.first : nil
    }
}
