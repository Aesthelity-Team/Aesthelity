import Foundation

struct SavedPersonalAnalysis: Codable {
    let schemaVersion: Int
    let routineID: UUID
    let request: AnalysisRequestPayload
    let response: AnalysisResponsePayload
    let productNames: [String: String]
    let savedAt: Date
    var confidenceInputKey: Data? = nil
}

struct ResearchSkin: Codable, Equatable {
    let skinType: String?
    let concerns: [String]
}

/// Sent with an analysis so the research is tailored to the person.
struct ResearchContext: Codable, Equatable {
    let productNames: [String: String]
    let skin: ResearchSkin
    let allergenNames: [String]

    static func make(profile: SkinProfile, names: [String: String]) -> ResearchContext {
        let allergens = profile.ingredientAllergens.mode == .specific
            ? profile.ingredientAllergens.ingredientIDs.map { $0.replacingOccurrences(of: "-", with: " ") }.sorted()
            : []
        return ResearchContext(
            productNames: names,
            skin: ResearchSkin(skinType: profile.skinType?.title, concerns: profile.concerns.map(\.title).sorted()),
            allergenNames: allergens
        )
    }
}

enum PersonalAnalysisInput {
    /// Apply only a validated response for these exact step IDs and label rows.
    /// Product identity, label text, list attestation and step order stay intact.
    static func refreshingVerifiedSteps(_ steps: [RoutineStepItem], request: AnalysisRequestPayload,
                                        response: AnalysisResponsePayload) throws -> [RoutineStepItem] {
        guard let verification = response.ingredientVerification else { return steps }
        guard steps.map({ $0.id.uuidString }) == request.products.map(\.productID) else {
            throw APIClientError.invalidResponse
        }
        let rows = try verification.validatedRows(for: request, catalogVersion: response.activeCatalogVersion)
        return try steps.map { step in
            guard var snapshot = step.product else { return step }
            guard let verified = rows[step.id.uuidString], verified.map(\.originalText) == snapshot.ingredientNames else {
                throw APIClientError.invalidResponse
            }
            snapshot.normalizedIngredients = verified
            return RoutineStepItem(id: step.id, stepNumber: step.stepNumber, title: step.title, subtitle: step.subtitle,
                state: step.state, hasClash: step.hasClash, productId: step.productId, product: snapshot)
        }
    }

    /// Snapshot strings are normalized with the active catalog. Old step labels
    /// without ingredient data stay unavailable; nothing substitutes demo inputs.
    static func make(
        steps: [RoutineStepItem],
        period: RoutinePeriod,
        normalizer: IngredientNormalizer,
        allergies: RecordedAllergiesPayload = AllergyRecording.unknown,
        research: ResearchContext? = nil
    ) -> AnalysisRequestPayload {
        let products = steps.map { step -> NormalizedProductIngredients in
            let snapshot = step.product
            let texts = snapshot?.ingredientNames ?? []
            let status: IngredientListStatus
            if texts.isEmpty {
                status = .unavailable
            } else if let raw = snapshot?.listStatus, let stored = IngredientListStatus(rawValue: raw) {
                status = stored
            } else {
                // Manual-product input has no attestation of list completeness.
                status = .partial
            }
            // Retain reviewed manual identities and provenance. The server
            // independently re-resolves originals and checks every claimed ID.
            if let snapshot,
               snapshot.normalizedIngredients.map(\.originalText) == texts,
               status != .unavailable {
                return NormalizedProductIngredients(productID: step.id.uuidString, listStatus: status,
                    ingredients: snapshot.normalizedIngredients, catalogVersion: normalizer.catalogVersion)
            }
            return normalizer.normalizeStoredProduct(
                id: step.id.uuidString, ingredientTexts: status == .unavailable ? [] : texts, listStatus: status
            )
        }
        return AnalysisRequestPayload(contractVersion: 1, period: period.rawValue.lowercased(),
                                      recordedAllergies: allergies,
                                      products: products, researchContext: research)
    }
}

/// What the person chose to record as allergies for an analysis.
/// Nothing is assumed: anything not explicitly chosen stays "unknown", which the
/// backend treats as incomplete and never as an empty allergy list.
enum AllergyRecording {
    static let modeUnknown = "unknown"
    static let modeNone = "none"
    static let modeSpecific = "specific"

    static let unknown = RecordedAllergiesPayload(status: "unknown", ingredientIDs: nil)

    static func payload(mode: String, ingredientIDs: [String]) -> RecordedAllergiesPayload {
        switch mode {
        case modeNone:
            return RecordedAllergiesPayload(status: "known", ingredientIDs: [])
        case modeSpecific:
            let ids = Array(Set(ingredientIDs)).sorted()
            // Choosing "specific" without picking any ingredient says nothing yet.
            return ids.isEmpty ? unknown : RecordedAllergiesPayload(status: "known", ingredientIDs: ids)
        default:
            return unknown
        }
    }
}
