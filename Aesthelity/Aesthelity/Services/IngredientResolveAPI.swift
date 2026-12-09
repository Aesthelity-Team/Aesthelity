import Foundation
import FirebaseAuth

// IngredientResolveAPI.swift — iOS client for #98 ingredient resolution.
// Calls POST /api/v1/ingredients/resolve (AI-primary by default). Review uses
// persist: false; Save (signed-in) uses persist: true with ManualProduct.id as
// productID. Manual full-list entry also sends format: analysis-input and
// listStatus: complete (listStatus is ignored without format). See
// Backend/README.md → "Ingredient resolution (#98)".

/// Request/response types for `POST /api/v1/ingredients/resolve` (#98).
struct IngredientResolveRequest: Encodable {
    let contractVersion: Int
    let ingredients: [String]
    let ai: Bool
    let productID: String?
    let persist: Bool
    let sourceType: String?
    /// When set, must be `analysis-input` so the backend attaches the #99 envelope.
    let format: String?
    /// Only applied when `format` is `analysis-input` (`complete` | `partial` | `unavailable`).
    let listStatus: String?
    /// Earlier reviewed rows are proposals only; the server revalidates every ID.
    let reviewedIngredients: [NormalizedIngredient]?

    init(
        ingredients: [String],
        ai: Bool = true,
        productID: String? = nil,
        persist: Bool = false,
        sourceType: String? = nil,
        format: String? = nil,
        listStatus: String? = nil,
        reviewedIngredients: [NormalizedIngredient]? = nil
    ) {
        self.contractVersion = 1
        self.ingredients = ingredients
        self.ai = ai
        self.productID = productID
        self.persist = persist
        self.sourceType = sourceType
        self.format = format
        self.listStatus = listStatus
        self.reviewedIngredients = reviewedIngredients
    }
}

struct IngredientResolveResponse: Decodable, Equatable {
    struct PersistenceReceipt: Decodable, Equatable {
        let productPath: String
    }

    let contractVersion: Int
    let status: String?
    let coverage: String?
    let failureCode: String?
    let providerStatus: String?
    let ingredients: [IngredientResolveRow]
    let persisted: PersistenceReceipt?
    /// Review and Save share row identity, shape and coverage validation.
    func validatedIngredients(for texts: [String]) throws -> [NormalizedIngredient] {
        let rows = ingredients.sorted { $0.index < $1.index }
        guard contractVersion == 1, ["ok", "degraded", "failed"].contains(status ?? ""),
              status != "ok" || failureCode == nil,
              rows.count == texts.count, rows.map(\.index) == Array(texts.indices),
              rows.map(\.originalText) == texts else { throw BackendAnalysisAPIError.invalidResponse }
        for row in rows {
            let candidates = row.candidateIDs ?? []
            guard let mapping = NormalizedIngredient.Mapping(rawValue: row.mapping),
                  [row.ingredientID, row.suggestedID].compactMap({ $0 }).allSatisfy(CanonicalIngredientID.isValid),
                  candidates.allSatisfy(CanonicalIngredientID.isValid), Set(candidates).count == candidates.count else {
                throw BackendAnalysisAPIError.invalidResponse
            }
            let valid: Bool
            switch mapping {
            case .confirmed: valid = row.ingredientID != nil && row.suggestedID == nil && candidates.isEmpty
            case .uncertain: valid = row.ingredientID == nil && candidates.isEmpty
            case .ambiguous: valid = row.ingredientID == nil && row.suggestedID == nil && candidates.count >= 2
            case .unmatched: valid = row.ingredientID == nil && row.suggestedID == nil && candidates.isEmpty
            }
            guard valid, row.reviewRequired != true || mapping != .confirmed, row.excluded != true || (mapping == .unmatched && !(row.exclusionReason ?? "").isEmpty),
                  row.excluded == true || row.exclusionReason == nil else {
                throw BackendAnalysisAPIError.invalidResponse
            }
        }
        let normalized = rows.map { $0.asNormalizedIngredient() }
        guard coverage == normalized.identityCoverage,
              status != "failed" || !normalized.contains(where: { $0.mapping == .confirmed }) else {
            throw BackendAnalysisAPIError.invalidResponse
        }
        return normalized
    }

}

/// Server-verified rows returned from routine analysis, scoped to its exact inputs.
struct IngredientVerificationPayload: Codable {
    struct Product: Codable {
        let productID: String
        let listStatus: String
        let coverage: String
        let status: String
        let ingredients: [IngredientResolveRow]
    }
    let contractVersion: Int
    let activeCatalogVersion: Int
    let resolverVersion: String
    let providerStatus: String
    let products: [Product]

    func validatedRows(for request: AnalysisRequestPayload, catalogVersion: Int) throws -> [String: [NormalizedIngredient]] {
        guard contractVersion == 1, activeCatalogVersion == catalogVersion,
              !resolverVersion.isEmpty, resolverVersion.count <= 128,
              products.map(\.productID) == request.products.map(\.productID),
              Set(products.map(\.productID)).count == products.count else { throw APIClientError.invalidResponse }
        var result: [String: [NormalizedIngredient]] = [:]
        for (product, expected) in zip(products, request.products) {
            guard product.listStatus == expected.listStatus.rawValue else { throw APIClientError.invalidResponse }
            let response = IngredientResolveResponse(contractVersion: 1, status: product.status, coverage: product.coverage,
                failureCode: providerStatus == "ok" ? nil : providerStatus, providerStatus: providerStatus,
                ingredients: product.ingredients, persisted: nil)
            result[product.productID] = try response.validatedIngredients(for: expected.ingredients.map(\.originalText))
        }
        return result
    }
}

/// A single Save attempt. Cloud and device storage are separate writes.
struct ManualProductSaveOutcome {
    let product: ManualProduct
    let coverage: String?
    let note: String?
    let error: String?

    var shouldDismiss: Bool { note == nil && error == nil }
}

@MainActor
enum ManualProductSaving {
    /// Inject both writes so regression tests exercise the same path as the form.
    static func save(
        _ reviewed: ManualProduct,
        coverage reviewCoverage: String?,
        persist: (() async throws -> IngredientResolveResponse)?,
        writeLocal: (ManualProduct) throws -> Void
    ) async -> ManualProductSaveOutcome {
        var product = reviewed
        var coverage = reviewCoverage
        var note: String?
        var cloudSaved = false
        var matchingFailed = false
        if let persist {
            do {
                let response = try await persist()
                guard response.persisted?.productPath == "productIngredients/\(reviewed.id.uuidString)" else {
                    throw BackendAnalysisAPIError.invalidResponse
                }
                let ingredients = try response.validatedIngredients(for: reviewed.ingredients.map(\.originalText))
                product.ingredients = ingredients
                coverage = response.coverage
                cloudSaved = true
                matchingFailed = response.status == "failed"
                if matchingFailed {
                    note = "Saved the unresolved ingredient rows on this device and to the cloud. Ingredient matching failed; the saved rows and coverage are shown here. Your entries are still here; try Save again to retry matching."
                } else if response.status == "degraded" {
                    note = "Saved on this device and to the cloud. Verified matches were preserved, but some rows could not be verified. Try Review ingredients again to retry matching."
                } else if ingredients != reviewed.ingredients || coverage != reviewCoverage {
                    note = "Saved on this device and to the cloud. Matching changed since Review; the latest saved matches and coverage are shown here."
                }
            } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled {
                    return ManualProductSaveOutcome(product: reviewed, coverage: reviewCoverage, note: nil,
                        error: "Save was cancelled. Your entries are still here; cloud save could not be confirmed. Try Save again.")
                }
                note = "Saved on this device using the reviewed matches. Cloud save could not be confirmed. Your entries are still here; try Save again to retry cloud matching and storage."
            }
        }
        do {
            try writeLocal(product)
            return ManualProductSaveOutcome(product: product, coverage: coverage, note: note, error: nil)
        } catch {
            let message = cloudSaved
                ? "\(matchingFailed ? "Ingredient matching failed. " : "")The ingredient list was saved to the cloud, but this device could not save your product. The latest cloud rows and your entries are still here. Try Save again."
                : "Your product could not be saved on this device. Your entries are still here.\(persist == nil ? "" : " Cloud save could not be confirmed.") Try Save again."
            return ManualProductSaveOutcome(product: product, coverage: coverage, note: nil, error: message)
        }
    }
}

struct IngredientResolveRow: Codable, Equatable {
    let index: Int
    let originalText: String
    let status: String?
    let mapping: String
    let ingredientID: String?
    let suggestedID: String?
    let candidateIDs: [String]?
    let normalizedName: String?
    let bestGuess: String?
    let explanation: String?
    let reason: String?
    let canonicalName: String?

    var tier: String? = nil
    var source: String? = nil
    var correction: NormalizedIngredient.Correction? = nil
    var analysisKnowledge: String? = nil
    var excluded: Bool? = nil
    var exclusionReason: String? = nil
    var resolutionMethod: String? = nil
    var resolverVersion: String? = nil
    var resolutionCatalogVersion: String? = nil
    var reviewRequired: Bool? = nil

    /// Maps a backend resolve row into the app's stored `NormalizedIngredient` shape.
    ///
    /// Display rules for the manual-entry review list:
    /// - confirmed → identified (no warning)
    /// - CosIng / catalog uncertain with suggestedID → best guess via suggestedID
    /// - AI tentative without a catalog ID → unmatched + warning carrying the best guess
    /// - ambiguous / unmatched → keep existing warning style
    func asNormalizedIngredient() -> NormalizedIngredient {
        var result = baseNormalizedIngredient()
        result.canonicalName = canonicalName ?? normalizedName
        result.tier = tier
        result.source = source
        result.correction = correction
        result.analysisKnowledge = analysisKnowledge
        result.resolutionMethod = resolutionMethod
        result.resolverVersion = resolverVersion
        result.resolutionCatalogVersion = resolutionCatalogVersion
        result.reviewRequired = reviewRequired ?? false
        if excluded == true { result.exclusionReason = exclusionReason }
        return result
    }

    private func baseNormalizedIngredient() -> NormalizedIngredient {
        let mappingValue = NormalizedIngredient.Mapping(rawValue: mapping) ?? .unmatched
        let candidates = candidateIDs ?? []
        switch mappingValue {
        case .confirmed:
            if let id = ingredientID, CanonicalIngredientID.isValid(id) {
                return NormalizedIngredient(originalText: originalText, status: .matched(ingredientID: id), warning: nil)
            }
            return NormalizedIngredient(
                originalText: originalText,
                status: .unmatched,
                warning: NormalizationWarning(
                    input: originalText,
                    message: explanation ?? reason ?? "Identified match could not be stored."
                )
            )
        case .uncertain:
            if let id = suggestedID, CanonicalIngredientID.isValid(id) {
                let guess = bestGuess ?? canonicalName ?? normalizedName ?? id
                return NormalizedIngredient(
                    originalText: originalText,
                    status: .uncertain(suggestedID: id),
                    warning: NormalizationWarning(
                        input: originalText,
                        message: "Best guess: \(guess). \(explanation ?? reason ?? "Not approved for analysis yet.")"
                    )
                )
            }
            let guess = bestGuess ?? canonicalName ?? normalizedName
            let detail: String
            if let guess, !guess.isEmpty {
                detail = "Best guess: \(guess). \(explanation ?? reason ?? "Identity is uncertain.")"
            } else {
                detail = explanation ?? reason ?? "Identity is uncertain."
            }
            return NormalizedIngredient(
                originalText: originalText,
                status: .unmatched,
                warning: NormalizationWarning(input: originalText, message: detail)
            )
        case .ambiguous:
            let ids = candidates.filter(CanonicalIngredientID.isValid)
            if ids.count >= 2 {
                return NormalizedIngredient(
                    originalText: originalText,
                    status: .ambiguous(candidateIDs: ids),
                    warning: NormalizationWarning(
                        input: originalText,
                        message: explanation ?? reason ?? "\"\(originalText)\" could refer to more than one ingredient."
                    )
                )
            }
            return NormalizedIngredient(
                originalText: originalText,
                status: .unmatched,
                warning: NormalizationWarning(
                    input: originalText,
                    message: explanation ?? reason ?? "\"\(originalText)\" could not be identified."
                )
            )
        case .unmatched:
            return NormalizedIngredient(
                originalText: originalText,
                status: .unmatched,
                warning: NormalizationWarning(
                    input: originalText,
                    message: explanation ?? reason ?? "\"\(originalText)\" does not match any known ingredient."
                )
            )
        }
    }
}

extension BackendAnalysisAPI {
    /// Resolve label strings through the #98 backend (AI-primary by default).
    func resolveIngredients(
        _ texts: [String],
        productID: String? = nil,
        persist: Bool = false,
        sourceType: String? = "manual",
        ai: Bool = true,
        format: String? = nil,
        listStatus: String? = nil,
        reviewedIngredients: [NormalizedIngredient]? = nil
    ) async throws -> IngredientResolveResponse {
        let root = try baseURL()
        let url = root
            .appendingPathComponent("api")
            .appendingPathComponent("v1")
            .appendingPathComponent("ingredients")
            .appendingPathComponent("resolve")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let user = Auth.auth().currentUser {
            do {
                let token = try await user.getIDToken()
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            } catch {
                throw BackendAnalysisAPIError.authenticationTokenUnavailable
            }
        }
        let payload = IngredientResolveRequest(
            ingredients: texts,
            ai: ai,
            productID: productID,
            persist: persist,
            sourceType: persist ? sourceType : nil,
            format: format,
            listStatus: listStatus,
            reviewedIngredients: reviewedIngredients
        )
        request.httpBody = try encoder.encode(payload)
        let (data, response) = try await session.data(for: request)
        try requireSuccess(response, data: data)
        let decoded = try decoder.decode(IngredientResolveResponse.self, from: data)
        guard decoded.contractVersion == 1 else {
            throw BackendAnalysisAPIError.invalidResponse
        }
        return decoded
    }
}
