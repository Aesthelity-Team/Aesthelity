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
    var id: String { productID }
}

struct IngredientExplanationsResponse: Decodable, Equatable {
    let contractVersion: Int
    let products: [IngredientExplanationProduct]
    let disclaimer: String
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
