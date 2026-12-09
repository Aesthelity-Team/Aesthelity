import Foundation

struct LayeringGuidance {
    struct Step: Identifiable {
        let id: UUID
        let name: String
        let explanation: String
    }

    let steps: [Step]
    let isIncomplete: Bool
    let cautions: [String]

    static let sourceURL = URL(string: "https://www.aad.org/public/everyday-care/skin-care-basics/care/apply-skin-care-certain-order")
    private static let unknownOrderExplanation = "More product-type or usage information is needed to suggest a position."
    static let disclaimer = "General guidance only. Follow product directions and your clinician’s advice. Application order does not establish compatibility or guarantee safety."

    private enum Stage: Int {
        case cleanse, treatment, moisturize, sunscreen

        var explanation: String {
            switch self {
            case .cleanse: return "Cleansing comes before leave-on products."
            case .treatment: return "Serums and treatments generally follow cleansing and precede moisturizer. Follow the label for product-specific directions."
            case .moisturize: return "Moisturizer generally follows leave-on treatments."
            case .sunscreen: return "For daytime use, apply sunscreen after moisturizer and follow its label."
            }
        }
    }

    static func evaluate(_ inputs: [RoutineStepItem], period: RoutinePeriod) -> Self {
        let rows = inputs.enumerated().map { index, step -> (Int, RoutineStepItem, Stage?) in
            // Basic category guidance does not require a complete ingredient list.
            // Ingredient compatibility is assessed separately by routine analysis.
            guard let product = step.product else { return (index, step, nil) }
            let stage: Stage?
            switch product.category {
            case .cleanser: stage = .cleanse
            case .serum, .treatment: stage = .treatment
            case .moisturizer: stage = .moisturize
            case .sunscreen: stage = period == .am ? .sunscreen : nil
            default: stage = nil
            }
            return (index, step, stage)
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
        // A partial sequence could imply an unsupported position for an unknown product.
        let ordered = incomplete ? rows : rows.sorted {
            let left = $0.2?.rawValue ?? 0
            let right = $1.2?.rawValue ?? 0
            return left == right ? $0.0 < $1.0 : left < right
        }
        return Self(
            steps: ordered.map { _, step, stage in
                Step(id: step.id, name: step.title,
                     explanation: stage?.explanation ?? unknownOrderExplanation)
            },
            isIncomplete: incomplete,
            cautions: cautions
        )
    }
}
