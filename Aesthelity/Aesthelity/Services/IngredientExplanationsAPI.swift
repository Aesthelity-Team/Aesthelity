import Foundation

/// Plain-language ingredient explanations from `POST /api/v1/ingredient-explanations`.
/// General information only. It never changes an analysis result.
struct IngredientExplanationProductPayload: Encodable, Equatable {
    let productID: String
    let ingredientTexts: [String]
}

/// The only personal fact sent for explanations: skin type. Concerns stay on the device.
struct ExplanationSkin: Encodable, Equatable {
    let skinType: String?
}

struct IngredientExplanationsPayload: Encodable {
    var contractVersion: Int = 1
    let products: [IngredientExplanationProductPayload]
    /// Skin type only, so the second sentence can relate to this person's skin type.
    var skin: ExplanationSkin? = nil
    /// Ingredients the analysis flagged. Only those (and active ingredients) are written by the AI.
    var flagged: [String]? = nil
}

/// A web page behind a note, so the reader can check it.
struct IngredientSourceLink: Decodable, Equatable {
    let title: String?
    let url: String?
    let publisher: String?
    let checked: Bool?
}

/// "May clog pores", "May cause breakouts for some people" or "May be drying", each with its source.
struct IngredientConcernItem: Decodable, Equatable, Identifiable {
    let type: String
    let label: String
    let note: String
    let howCommon: String?
    let confidence: String?
    let source: IngredientSourceLink?
    var id: String { type }
}

/// What a safety reviewer (for example CIR, SCCS or the FDA) says about the ingredient in cosmetics, in its own words.
struct IngredientAssessment: Decodable, Equatable {
    let publisher: String?
    let quote: String
    let source: IngredientSourceLink?
    let disclaimer: String?
}

/// status: "found", "none-found" (we looked and no page said so) or "not-checked" (no profile yet).
struct IngredientConcerns: Decodable, Equatable {
    let status: String?
    let items: [IngredientConcernItem]?
    let message: String?
    let assessment: IngredientAssessment?
}

/// A name our catalog could not match that the AI identified (and, when needed, looked up on the web).
struct IdentifiedIngredient: Decodable, Equatable, Identifiable {
    let originalText: String
    let name: String
    let summary: String?
    /// "exact", "high", "medium" or "low".
    let confidence: String?
    /// "web" or "ai".
    let source: String?
    let activeLooking: Bool?
    let concerns: IngredientConcerns?
    var id: String { originalText }

    var confidenceLabel: String {
        switch confidence {
        case "exact": return "Exact name match"
        case "high": return "High confidence"
        case "medium": return "Medium confidence"
        case "low": return "Low confidence, please double-check"
        default: return "Identified by AI"
        }
    }
}

struct IngredientExplanation: Decodable, Equatable, Identifiable {
    let id: String
    let name: String
    /// One sentence: what the ingredient is for.
    let summary: String
    /// One sentence: how that relates to this person's skin. Empty when only database wording exists.
    let detail: String
    /// "ai", "cache", or "fallback" (database wording when no plain-language text was available).
    let source: String?
    /// False for ingredients that only show the free database wording (shown as a short list).
    var focus: Bool? = nil
    /// True when the analysis flagged this ingredient.
    var flagged: Bool? = nil
    /// Pore, breakout and dryness notes (and a reviewer's statement, when there is one).
    var concerns: IngredientConcerns? = nil

    var isFocus: Bool { focus ?? true }
    var isFlagged: Bool { flagged ?? false }

    /// Where the information comes from, so the reader knows what they are looking at.
    var sourceNote: String {
        source == "fallback" || source == "database"
            ? "Source: EU CosIng ingredient database."
            : "Source: EU CosIng ingredient database. Wording simplified by AI."
    }
}

struct IngredientExplanationGroup: Decodable, Equatable, Identifiable {
    let groupID: String
    let title: String
    let ingredients: [IngredientExplanation]
    var id: String { groupID }
}

struct IngredientExplanationProduct: Decodable, Equatable, Identifiable {
    let productID: String
    let overview: String
    let groups: [IngredientExplanationGroup]
    let unmatchedTexts: [String]?
    /// Names the catalog could not match that the AI identified.
    var identifiedIngredients: [IdentifiedIngredient]? = nil
    var id: String { productID }
}

struct IngredientExplanationsResponse: Decodable, Equatable {
    let contractVersion: Int
    let products: [IngredientExplanationProduct]
    let disclaimer: String
    /// "ok" when the list came from the AI provider; anything else means a fallback list. Optional so older responses still decode.
    var providerStatus: String? = nil
}

enum IngredientExplanationInput {
    /// Label strings per product: de-duplicated within the product, original order, at most 200 each.
    /// Products without a usable ingredient list are kept (empty) so the screen can say so.
    static func products(from request: AnalysisRequestPayload) -> [IngredientExplanationProductPayload] {
        request.products.prefix(12).map { product in
            var seen = Set<String>()
            var texts: [String] = []
            for ingredient in product.ingredients {
                let text = ingredient.originalText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, text.count <= 200, seen.insert(text.lowercased()).inserted else { continue }
                texts.append(text)
            }
            return IngredientExplanationProductPayload(productID: product.productID, ingredientTexts: Array(texts.prefix(200)))
        }
    }
}
