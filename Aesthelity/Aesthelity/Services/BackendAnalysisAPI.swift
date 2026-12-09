import Foundation

struct ProductListResponse: Decodable {
    let contractVersion: Int
    let products: [DemoProduct]
}

struct RecordedAllergiesPayload: Codable, Equatable {
    let status: String
    let ingredientIDs: [String]?

    private enum CodingKeys: String, CodingKey {
        case status, ingredientIDs
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(status, forKey: .status)
        try container.encodeIfPresent(ingredientIDs, forKey: .ingredientIDs)
    }
}

struct AnalysisRequestPayload: Codable, Equatable {
    let contractVersion: Int
    let period: String
    let recordedAllergies: RecordedAllergiesPayload
    let products: [NormalizedProductIngredients]
    /// What the research step needs to tailor its findings. Skin type, concerns and listed
    /// allergen names only; no name, email or account ID. Older saved analyses have none.
    var researchContext: ResearchContext? = nil
}

/// Keep new server values round-trippable in saved analyses while letting the
/// UI handle them conservatively. A recognized wire "unknown" is distinct.
enum AnalysisValue<Value: RawRepresentable & Equatable>: Codable, Equatable where Value.RawValue == String {
    case known(Value)
    case unknown(String)

    init(from decoder: Decoder) throws {
        let rawValue = try decoder.singleValueContainer().decode(String.self)
        if let value = Value(rawValue: rawValue) {
            self = .known(value)
        } else {
            self = .unknown(rawValue)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .known(let value): try container.encode(value.rawValue)
        case .unknown(let rawValue): try container.encode(rawValue)
        }
    }
}

enum AnalysisOutcome: String {
    case noFindings, findings, unknown
}

enum AnalysisCompleteness: String {
    case complete, incomplete
}

enum AnalysisFindingOutcome: String {
    case caution, conflict, allergen, unknown

    var isSupported: Bool { self != .unknown }
}

enum AnalysisRuleStatus: String {
    case approved
    case aiAssisted = "ai-assisted"
    case systemCoverage = "system-coverage"
}

enum AnalysisSeverity: String {
    case low, moderate, high
}

struct AnalysisResponsePayload: Codable {
    let contractVersion: Int
    let ruleVersion: String
    let period: String
    let activeCatalogVersion: Int
    let outcome: AnalysisValue<AnalysisOutcome>
    let completeness: AnalysisValue<AnalysisCompleteness>
    let productIDs: [String]
    let findings: [AnalysisFindingPayload]
    let limitations: [String]
    let displayLabel: String?
    var coverage: AnalysisCoveragePayload? = nil
    var ingredientVerification: IngredientVerificationPayload? = nil
    let summary: String?

    fileprivate enum CodingKeys: String, CodingKey {
        case contractVersion, ruleVersion, period, activeCatalogVersion, outcome
        case completeness, productIDs, findings, limitations, displayLabel, coverage, summary, ingredientVerification
    }

    var hasCompleteCoverage: Bool {
        coverage.map { $0.status == .known(.complete) }
            ?? (completeness == .known(.complete))
    }

    var isLimitedCoverage: Bool {
        !hasCompleteCoverage
    }

    var hasIncompleteAssessment: Bool {
        completeness != .known(.complete)
            || (coverage.map { $0.status != .known(.complete) } ?? false)
            || findings.contains { !$0.isSupported }
            || (outcome != .known(.noFindings) && outcome != .known(.findings))
    }

    var checkStatusLabel: String {
        hasIncompleteAssessment ? "Incomplete check" : "Complete check"
    }

    var showsNoFindings: Bool {
        outcome == .known(.noFindings) && findings.isEmpty && !hasIncompleteAssessment
    }

    /// None of our saved interaction rules apply, so nothing was checked. Neutral, never the green "no conflicts" card.
    var noRulesApply: Bool {
        showsNoFindings && coverage?.noApplicableRules == true
    }

    var clearTitle: String {
        noRulesApply ? Self.noRulesTitle : Self.noFindingsTitle
    }

    var clearExplanation: String {
        noRulesApply ? Self.noRulesExplanation : Self.noFindingsExplanation
    }

    static let noFindingsTitle = "No recorded conflicts"
    static let noFindingsExplanation = "The available evidence did not identify a conflict in this routine. This is not a safety guarantee."
    static let noRulesTitle = "No saved rules apply"
    static let noRulesExplanation = "We check for a small set of known interactions, such as retinol with exfoliating acids. None of them apply to these ingredients, so nothing was checked. This is not a safety guarantee."
    static let incompleteTitle = "We couldn’t fully check this routine"
}

extension AnalysisResponsePayload {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        contractVersion = try values.decode(Int.self, forKey: .contractVersion)
        ruleVersion = try values.decode(String.self, forKey: .ruleVersion)
        period = try values.decode(String.self, forKey: .period)
        activeCatalogVersion = try values.decode(Int.self, forKey: .activeCatalogVersion)
        outcome = try values.decode(AnalysisValue<AnalysisOutcome>.self, forKey: .outcome)
        completeness = try values.decode(AnalysisValue<AnalysisCompleteness>.self, forKey: .completeness)
        productIDs = try values.decode([String].self, forKey: .productIDs)
        findings = try values.decode([AnalysisFindingPayload].self, forKey: .findings)
        limitations = try values.decode([String].self, forKey: .limitations)
        coverage = try values.decodeIfPresent(AnalysisCoveragePayload.self, forKey: .coverage)
        ingredientVerification = try values.decodeIfPresent(IngredientVerificationPayload.self, forKey: .ingredientVerification)
        if outcome == .known(.unknown), values.contains(.displayLabel), try values.decodeNil(forKey: .displayLabel) {
            throw DecodingError.dataCorruptedError(
                forKey: .displayLabel, in: values, debugDescription: "Unknown results must omit displayLabel."
            )
        }
        displayLabel = try values.decodeIfPresent(String.self, forKey: .displayLabel)
        summary = try values.decodeIfPresent(String.self, forKey: .summary)
    }
}

struct AnalysisFindingPayload: Codable, Equatable {
    let ruleID: String
    let ruleStatus: AnalysisValue<AnalysisRuleStatus>
    let outcome: AnalysisValue<AnalysisFindingOutcome>
    let categoryID: String
    let severity: AnalysisValue<AnalysisSeverity>?
    let productIDs: [String]
    let ingredientIDs: [String]
    let matchedClassIDs: [String]?
    let explanation: String
    let reason: String
    let limitations: [String]

    let findingID: String?
    let evidence: [AnalysisEvidencePayload]?
    let reasonCode: String?
    let originalText: String?
    let rowIndex: Int?
    /// A short suggestion of what to change. Only AI-researched findings carry one.
    var action: String? = nil

    private enum CodingKeys: String, CodingKey {
        case ruleID, ruleStatus, outcome, categoryID, severity, productIDs, ingredientIDs
        case matchedClassIDs, explanation, reason, limitations, findingID, evidence
        case reasonCode, originalText, rowIndex, action
    }

    var isUnknownOrCoverageGap: Bool {
        outcome == .known(.unknown) || categoryID == "coverage-gap"
    }

    var isSupported: Bool {
        guard case .known(let value) = outcome else { return false }
        return value.isSupported
    }

    var outcomeTitle: String {
        guard case .known(let value) = outcome else { return "Unknown" }
        return value.rawValue.capitalized
    }

    var severityLabel: String? {
        guard let severity else { return nil }
        guard case .known(let value) = severity else { return "Unknown severity" }
        return value.rawValue.capitalized
    }

    var badgeLabel: String? {
        isSupported ? severityLabel : "Unknown"
    }

    func affectedProductNames(_ names: [String: String]) -> String {
        productIDs.map { names[$0] ?? "Product" }.joined(separator: " · ")
    }

    var affectedProductTitle: String {
        productIDs.count == 1 ? "Affected product" : "Affected products"
    }

    var plainLanguageReason: String? {
        let internalCodes: Set<String> = [
            "coverage.ai-analysis-unavailable",
            "coverage.reference-context-incomplete",
            "coverage.reference-evidence-insufficient"
        ]
        guard !internalCodes.contains(ruleID),
              !internalCodes.contains(reasonCode ?? reason),
              !internalCodes.contains(reason) else { return nil }

        if isSupported {
            // AI responses put reference-processing details in reason. The card already has the explanation and evidence.
            return ruleStatus == .known(.aiAssisted) ? nil : reason
        }

        switch reasonCode ?? reason {
        case "allergy-status-unknown":
            return "We don’t know which allergies are recorded for this routine."
        case "analysis-incomplete":
            return "Some information or references needed to check this routine were unavailable."
        case "partial-list":
            return "The product’s ingredient list is incomplete."
        case "unavailable-list":
            return "The product’s ingredient list is unavailable."
        case "empty-ingredient-list":
            return "No ingredients are listed for this product."
        case "normalization-uncertain":
            return "We couldn’t confirm which ingredient this label refers to."
        case "normalization-unknown", "canonical-name-not-found":
            return "We couldn’t match this ingredient to a verified record."
        case "canonical-name-ambiguous":
            return "This ingredient name matches more than one record."
        case "allergy-id-not-in-canonical-records":
            return "We couldn’t match a recorded allergy to a verified ingredient."
        default:
            return outcome == .known(.unknown) && ruleStatus == .known(.approved) ? reason : nil
        }
    }

    private static let bundledIngredientNames: [String: String] = {
        guard let catalog = try? IngredientAliasCatalog.loadBundled() else { return [:] }
        return Dictionary(uniqueKeysWithValues: catalog.ingredients.map { ($0.id, $0.name) })
    }()

    var affectedIngredientText: String? {
        let names = ingredientLabel
        guard !names.isEmpty else { return nil }
        let title = originalText != nil || ingredientIDs.count == 1 ? "Affected ingredient" : "Affected ingredients"
        return "\(title): \(names)"
    }

    var ingredientLabel: String {
        if let originalText { return originalText }
        return ingredientIDs.map { id in
            Self.bundledIngredientNames[id] ?? id.replacingOccurrences(of: "-", with: " ").capitalized
        }.joined(separator: " · ")
    }
}

struct AnalysisCoveragePayload: Codable {
    let status: AnalysisValue<AnalysisCompleteness>
    let unknownIngredientCount: Int
    let missingReferenceCount: Int
    let limitations: [String]
    /// Identified ingredients missing evidence for one or more scoped checks.
    var analysisKnowledgeGapCount: Int? = nil
    /// True when none of our saved interaction rules apply, so nothing was checked.
    var noApplicableRules: Bool? = nil
    /// What the recorded-allergy check covered. Counts only. Absent when no allergies are recorded.
    var allergyCheck: AllergyCheckPayload? = nil

    var checks: [String: AnalysisCheckCoveragePayload]? = nil
    var identifiedIngredientCount: Int? = nil
    var limitedIngredients: [AnalysisLimitedIngredientPayload]? = nil
    var unidentifiedRows: [AnalysisUnidentifiedRowPayload]? = nil

    var identitySummary: String {
        unknownIngredientCount == 0 ? "All ingredients identified." :
            "\(unknownIngredientCount) ingredient\(unknownIngredientCount == 1 ? "" : "s") unidentified."
    }

    var analysisSummary: String {
        let count = limitedIngredients?.count ?? analysisKnowledgeGapCount ?? 0
        return count > 0 ? "Analysis information is limited for \(count) ingredient\(count == 1 ? "" : "s")." :
            "Review the checks assessed and the limits below."
    }

    private enum CodingKeys: String, CodingKey {
        case checks, identifiedIngredientCount, limitedIngredients, unidentifiedRows
        case status, unknownIngredientCount, missingReferenceCount, limitations, noApplicableRules, allergyCheck, analysisKnowledgeGapCount
    }
}

struct AnalysisCheckCoveragePayload: Codable {
    let status: String
    let requested: Bool
    let scope: String
    let assessedIngredientIDs: [String]
    let unassessedIngredientIDs: [String]

    var statusLabel: String {
        switch status {
        case "assessed": return "Assessed within the stated scope"
        case "partial": return "Partially assessed"
        case "not_applicable": return "Not applicable to this input"
        default: return "Not assessed"
        }
    }
    static func title(_ key: String) -> String {
        switch key {
        case "identity": return "Ingredient identity"
        case "recordedAllergens": return "Recorded allergens"
        case "interactions": return "Interactions"
        case "skinProfile": return "Skin profile guidance"
        default: return key
        }
    }
}

struct AnalysisLimitedIngredientPayload: Codable {
    let ingredientID: String
    let canonicalName: String
    let productIDs: [String]
    let checks: [String]
}

struct AnalysisUnidentifiedRowPayload: Codable {
    let productID: String
    let index: Int
    let originalText: String
}

extension AnalysisFindingPayload {
    var isCoverageOnly: Bool {
        !isSupported && (categoryID == "coverage-gap" || ruleID.hasPrefix("coverage."))
    }
}

struct AllergyCheckPayload: Codable, Equatable {
    let recordedCount: Int
    let matchCount: Int
    /// The person's own recorded allergies that were not found in the routine.
    var notFoundIDs: [String]? = nil
    let allIngredientsIdentified: Bool

    private static let ingredientNames: [String: String] = {
        guard let catalog = try? IngredientAliasCatalog.loadBundled() else { return [:] }
        return Dictionary(uniqueKeysWithValues: catalog.ingredients.map { ($0.id, $0.name) })
    }()

    static func displayName(for id: String) -> String {
        ingredientNames[id] ?? id.replacingOccurrences(of: "-", with: " ").capitalized
    }

    /// One line per recorded allergy that was not found. Shown with a check mark.
    var notFoundLines: [String] {
        let scope = allIngredientsIdentified ? "the ingredients list" : "the ingredients we could identify"
        return (notFoundIDs ?? []).map { "Your recorded allergy to \(Self.displayName(for: $0)) was not found in \(scope)." }
    }

    /// A note for matches and for ingredients we could not identify, or nil when there is nothing to add.
    var noteLine: String? {
        guard recordedCount > 0 else { return nil }
        var parts: [String] = []
        if matchCount > 0 {
            parts.append(matchCount == 1 ? "1 recorded allergy was flagged above." : "\(matchCount) recorded allergies were flagged above.")
        }
        if !allIngredientsIdentified {
            parts.append("Some ingredients could not be identified, so check the label.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

struct AnalysisEvidencePayload: Codable, Equatable {
    let referenceID: String
    let referenceVersion: Int
    let source: Source
    let claim: String

    private enum CodingKeys: String, CodingKey {
        case referenceID, referenceVersion, source, claim
    }

    struct Source: Codable, Equatable {
        let title: String
        let publisher: String
        let url: String
        let accessedOn: String

        private enum CodingKeys: String, CodingKey {
            case title, publisher, url, accessedOn
        }
    }
}

struct LiveAnalysisResult {
    let response: AnalysisResponsePayload
    let productNames: [String: String]
}

enum AnalysisDemoScenario: String, CaseIterable, Identifiable {
    case cautionPM
    case noFindingAM
    case allergyMatch
    case partialProduct
    case unavailableProduct

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cautionPM: return "Caution · PM"
        case .noFindingAM: return "No findings · AM"
        case .allergyMatch: return "Recorded allergy"
        case .partialProduct: return "Partial ingredient list"
        case .unavailableProduct: return "Unavailable ingredient list"
        }
    }

    var period: String {
        switch self {
        case .noFindingAM: return "am"
        case .cautionPM, .allergyMatch, .partialProduct, .unavailableProduct: return "pm"
        }
    }

    var productIDs: [String] {
        switch self {
        case .cautionPM: return ["serum_retinol", "treatment_exfoliant"]
        case .noFindingAM: return ["cleanser_gel", "serum_vitamin_c", "moisturizer_gel", "sunscreen_mineral"]
        case .allergyMatch: return ["mist_fragranced"]
        case .partialProduct: return ["mask_partial"]
        case .unavailableProduct: return ["sunscreen_unknown"]
        }
    }

    var allergyIDs: [String] {
        self == .allergyMatch ? ["limonene"] : []
    }

    var explanation: String {
        switch self {
        case .cautionPM:
            return "Fictional PM demo routine using products retrieved from the shared Firestore catalog."
        case .noFindingAM:
            return "Fictional AM demo routine using products retrieved from the shared Firestore catalog."
        case .allergyMatch:
            return "Demo profile records limonene as an allergy; this is not your saved profile."
        case .partialProduct:
            return "Uses the Firestore mask_partial record. Its ingredient list is explicitly partial."
        case .unavailableProduct:
            return "Uses the Firestore sunscreen_unknown record. Its ingredient list is completely unavailable."
        }
    }
}

enum BackendAnalysisAPIError: LocalizedError {
    case badURL
    case invalidResponse
    case server(status: Int, message: String)
    case missingProduct(String)
    case catalogVersionMismatch(expected: Int, received: Int)
    case authenticationRequired
    case authenticationTokenUnavailable

    var errorDescription: String? {
        switch self {
        case .badURL:
            return "The analysis API address is invalid."
        case .invalidResponse:
            return "The analysis API returned an unreadable response."
        case .server(_, let message):
            return message
        case .missingProduct(let productID):
            return "Product \(productID) was not returned by the Firestore catalog API."
        case .catalogVersionMismatch(let expected, let received):
            return "The app used alias catalog version \(expected), but the API analyzed version \(received). Reload the shared catalog and try again."
        case .authenticationRequired:
            return "Please sign in to analyze this routine."
        case .authenticationTokenUnavailable:
            return "Could not get your sign-in token. Please try again."
        }
    }
}

struct BackendAnalysisAPI {
    let session: URLSession
    let decoder = JSONDecoder()
    let encoder = JSONEncoder()

    init(session: URLSession = .shared) {
        self.session = session
    }

    func loadProducts() async throws -> [DemoProduct] {
        let url = try baseURL().appendingPathComponent("api/v1/products")
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        let (data, response) = try await session.data(for: request)
        try requireSuccess(response, data: data)
        let catalog = try decoder.decode(ProductListResponse.self, from: data)
        guard catalog.contractVersion == 1,
              Set(catalog.products.map(\.id)).count == catalog.products.count,
              catalog.products.allSatisfy({ !$0.id.isEmpty && !$0.name.isEmpty }) else {
            throw BackendAnalysisAPIError.invalidResponse
        }
        return catalog.products
    }

    func analyze(scenario: AnalysisDemoScenario) async throws -> LiveAnalysisResult {
        let root = try baseURL()
        let products = try await loadProducts()
        let selectedProducts = try scenario.productIDs.map { productID in
            guard let product = products.first(where: { $0.id == productID }) else {
                throw BackendAnalysisAPIError.missingProduct(productID)
            }
            return product
        }

        let aliasCatalog = try await IngredientAliasCatalogService(session: session).loadCatalog()
        let normalizer = IngredientNormalizer(catalog: aliasCatalog)
        let normalizedProducts = selectedProducts.map(normalizer.normalizeCatalogProduct)
        let payload = AnalysisRequestPayload(
            contractVersion: 1,
            period: scenario.period,
            recordedAllergies: RecordedAllergiesPayload(status: "known", ingredientIDs: scenario.allergyIDs),
            products: normalizedProducts
        )

        let analysisURL = root.appendingPathComponent("api").appendingPathComponent("v1").appendingPathComponent("analyses")
        var analysisRequest = URLRequest(url: analysisURL)
        analysisRequest.httpMethod = "POST"
        analysisRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")

        analysisRequest.httpBody = try encoder.encode(payload)
        let (analysisData, analysisResponse) = try await session.data(for: analysisRequest)
        try requireSuccess(analysisResponse, data: analysisData)

        let result = try decoder.decode(AnalysisResponsePayload.self, from: analysisData)
        guard result.contractVersion == 1,
              result.activeCatalogVersion == aliasCatalog.version || result.ingredientVerification != nil else {
            throw BackendAnalysisAPIError.catalogVersionMismatch(
                expected: aliasCatalog.version,
                received: result.activeCatalogVersion
            )
        }
        try AccountDataAPI.validate(result, for: payload, catalogVersion: aliasCatalog.version)
        let names = Dictionary(uniqueKeysWithValues: selectedProducts.map { ($0.id, $0.name) })
        return LiveAnalysisResult(response: result, productNames: names)
    }

    /// Protected analysis for real inputs; never substitutes a fictional scenario.
    /// The caller owns loading/error presentation and retains local data on failure.
    @MainActor
    static func analyzeAuthenticated(
        payload: AnalysisRequestPayload,
        expectedCatalogVersion: Int,
        baseURL: URL,
        token: @escaping () async throws -> String = FirebaseAPITokenProvider.token
    ) async throws -> AnalysisResponsePayload {
        let client = try AuthenticatedAPIClient(baseURL: baseURL, token: token)
        return try await analyzeAuthenticated(payload: payload, expectedCatalogVersion: expectedCatalogVersion, client: client)
    }

    /// Uses the session-bound client supplied by AccountDataAPI.
    @MainActor
    static func analyzeAuthenticated(
        payload: AnalysisRequestPayload,
        expectedCatalogVersion: Int,
        client: AuthenticatedAPIClient,
        timeout: TimeInterval = 30
    ) async throws -> AnalysisResponsePayload {
        let result = try await client.post(
            ["api", "v1", "analyses"], body: payload, as: AnalysisResponsePayload.self, timeout: timeout
        )
        try AccountDataAPI.validate(result, for: payload, catalogVersion: expectedCatalogVersion)
        return result
    }

    func baseURL() throws -> URL {
        let configured = Bundle.main.object(forInfoDictionaryKey: "AesthelityAPIBaseURL") as? String
            ?? "http://127.0.0.1:8765"
        guard let url = URL(string: configured),
              url.scheme == "https" || (url.scheme == "http"
                  && ["127.0.0.1", "localhost", "[::1]"].contains(url.host ?? "")),
              url.host != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw BackendAnalysisAPIError.badURL
        }
        return url
    }

    func requireSuccess(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw BackendAnalysisAPIError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            let problem = try? decoder.decode(APIErrorEnvelope.self, from: data)
            throw BackendAnalysisAPIError.server(
                status: http.statusCode,
                message: problem?.error.message ?? "Analysis API request failed (HTTP \(http.statusCode))."
            )
        }
    }
}

private struct APIErrorEnvelope: Decodable {
    struct Problem: Decodable {
        let code: String
        let message: String
    }
    let error: Problem
}
