import FirebaseAuth
import Foundation

/// Separate from the token-free loopback demo configuration. An empty value
/// deliberately leaves account operations unavailable until HTTPS is deployed.
enum ProtectedAPIConfiguration {
@MainActor static func baseURL(bundle: Bundle = .main) throws -> URL {
    guard let value = bundle.object(forInfoDictionaryKey: "AesthelityProtectedAPIBaseURL") as? String,
          !value.isEmpty,
          let url = URL(string: value) else {
        throw APIClientError.configuration
    }

    let scheme = url.scheme?.lowercased()
    let host = url.host?.lowercased()
    let isHTTPS = scheme == "https"

    #if DEBUG
    let isLocalHTTP = scheme == "http"
        && ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host ?? "")
    #else
    let isLocalHTTP = false
    #endif

    guard (isHTTPS || isLocalHTTP),
          host != nil,
          url.user == nil,
          url.password == nil,
          url.query == nil,
          url.fragment == nil else {
        throw APIClientError.configuration
    }

    return url
    }
}

struct AccountIdentity: Equatable {
    let uid: String
    let session: String

    @MainActor static func current() -> Self? {
        guard let user = Auth.auth().currentUser, !user.isAnonymous else { return nil }
        let auth = FirebaseAuthService.shared
        guard auth.isAuthenticated, !auth.isAnonymous, auth.userId == user.uid else { return nil }
        return Self(uid: user.uid, session: String(describing: ObjectIdentifier(user)) + auth.apiSessionRevision.uuidString)
    }
}

private struct PrivateWrite<Value: Encodable>: Encodable {
    let contractVersion = 1
    let data: Value
}

private struct PrivateRecord<Value: Decodable>: Decodable {
    let id: String
    let ownerUID: String
    let data: Value
}

private struct PrivateResponse<Value: Decodable>: Decodable {
    let contractVersion: Int
    let record: PrivateRecord<Value>
}

private struct PrivateIDList: Decodable {
    struct Entry: Decodable {
        let id: String
        let ownerUID: String
    }
    let contractVersion: Int
    let records: [Entry]
}

private struct PrivateDeleteResponse: Decodable {
    let contractVersion: Int
    let deleted: Bool
    let id: String
}

private struct ProductLookupResponse: Decodable {
    let contractVersion: Int
    let product: DemoProduct
}

/// Every operation is bound to the Firebase user object that started it.
/// Sign-out/re-sign-in, including to the same UID, invalidates its completion.
@MainActor
struct AccountDataAPI {
    let identity: AccountIdentity
    private let currentIdentity: () -> AccountIdentity?
    private let client: AuthenticatedAPIClient

    init(baseURL: URL, identity: AccountIdentity,
         currentIdentity: @escaping () -> AccountIdentity? = AccountIdentity.current,
         token: @escaping () async throws -> String = FirebaseAPITokenProvider.token,
         transport: AuthenticatedAPIClient.Transport? = nil) throws {
        self.identity = identity
        self.currentIdentity = currentIdentity
        let boundToken: () async throws -> String = {
            guard currentIdentity() == identity else { throw APIClientError.signInRequired }
            let credential = try await token()
            guard currentIdentity() == identity else { throw APIClientError.signInRequired }
            return credential
        }
        if let transport {
            client = try AuthenticatedAPIClient(baseURL: baseURL, token: boundToken, transport: transport)
        } else {
            client = try AuthenticatedAPIClient(baseURL: baseURL, token: boundToken)
        }
    }

    static func configured() throws -> Self {
        guard let identity = AccountIdentity.current() else { throw APIClientError.signInRequired }
        return try Self(baseURL: ProtectedAPIConfiguration.baseURL(), identity: identity)
    }

    #if DEBUG && !targetEnvironment(simulator)
    /// Fetches catalog data through the same signed-in HTTPS session as analysis.
    func catalogProducts() async throws -> [DemoProduct] {
        try checkSession()
        let response = try await client.get(["api", "v1", "products"], as: ProductListResponse.self)
        try checkSession()
        guard response.contractVersion == 1,
              Set(response.products.map(\.id)).count == response.products.count,
              response.products.allSatisfy({ !$0.id.isEmpty && !$0.name.isEmpty }) else {
            throw APIClientError.invalidResponse
        }
        return response.products
    }
    #endif

    func barcodeMatch(key: String) async throws -> BarcodeMatch {
        try checkSession()
        guard RetailBarcode.key(for: key) == key else { throw APIClientError.invalidResponse }
        let productID = "obf-\(key)"
        let response: ProductLookupResponse
        do {
            response = try await client.get(
                ["api", "v1", "products", productID],
                as: ProductLookupResponse.self
            )
        } catch APIClientError.notFound {
            try checkSession()
            return .missing
        }
        try checkSession()
        guard response.contractVersion == 1,
              response.product.id == productID,
              !response.product.isFictional,
              !response.product.name.isEmpty else { throw APIClientError.invalidResponse }
        return .product(response.product)
    }

    func createLibraryProduct(_ product: ProductDetailItem) async throws {
        try checkSession()
        let response = try await client.post(
            ["api", "v1", "users", identity.uid, "library"], body: PrivateWrite(data: LibrarySnapshot(product)),
            as: PrivateResponse<LibrarySnapshot>.self
        )
        let _: LibrarySnapshot = try validated(response, id: product.libraryID)
    }

    func libraryRecords() async throws -> [LibraryRecord] {
        try checkSession()
        let response = try await client.get(["api", "v1", "users", identity.uid, "library"], as: LibraryListResponse.self)
        try checkSession()
        guard response.contractVersion == 1,
              response.records.allSatisfy({ $0.ownerUID == identity.uid }) else { throw APIClientError.invalidResponse }
        return response.records
    }

    func removeLibraryProduct(_ id: String) async throws {
        try checkSession()
        let response = try await client.delete(path("library", id), as: LibraryDeleteResponse.self)
        try checkSession()
        guard response.contractVersion == 1, !response.saved else { throw APIClientError.invalidResponse }
    }

    func checkSession() throws {
        try Task.checkCancellation()
        guard currentIdentity() == identity else { throw APIClientError.signInRequired }
    }

    func load<Value: Decodable>(_ kind: String, id: String, as: Value.Type) async throws -> Value {
        try checkSession()
        let response = try await client.get(path(kind, id), as: PrivateResponse<Value>.self)
        return try validated(response, id: id)
    }

    func save<Value: Codable>(_ value: Value, kind: String, id: String) async throws {
        try checkSession()
        let response = try await client.put(path(kind, id), body: PrivateWrite(data: value), as: PrivateResponse<Value>.self)
        let _: Value = try validated(response, id: id)
    }

    /// The first analysis of a routine researches trusted sources on the web, which can take
    /// about a minute, so this call waits up to 150 seconds. Repeats are cached and fast.
    func analyze(_ payload: AnalysisRequestPayload, catalogVersion: Int) async throws -> AnalysisResponsePayload {
        try checkSession()
        let response = try await BackendAnalysisAPI.analyzeAuthenticated(
            payload: payload, expectedCatalogVersion: catalogVersion, client: client, timeout: 150
        )
        try checkSession()
        return response
    }

    func explainIngredients(products: [IngredientExplanationProductPayload], skin: ExplanationSkin? = nil, flagged: [String]? = nil) async throws -> IngredientExplanationsResponse {
        try checkSession()
        let response = try await client.post(
            ["api", "v1", "ingredient-explanations"],
            body: IngredientExplanationsPayload(products: products, skin: skin, flagged: flagged),
            as: IngredientExplanationsResponse.self
        )
        try checkSession()
        guard response.contractVersion == 1 else { throw APIClientError.invalidResponse }
        return response
    }

    nonisolated static func validate(_ response: AnalysisResponsePayload, for payload: AnalysisRequestPayload, catalogVersion: Int) throws {
        let expectedIDs = payload.products.map(\.productID)
        guard response.contractVersion == 1, response.contractVersion == payload.contractVersion,
              response.activeCatalogVersion >= 0,
              (response.activeCatalogVersion == catalogVersion
               || response.ingredientVerification?.activeCatalogVersion == response.activeCatalogVersion),
              response.period == payload.period,
              response.productIDs.count == expectedIDs.count,
              Set(response.productIDs) == Set(expectedIDs),
              response.completeness == .known(.complete) || response.completeness == .known(.incomplete),
              response.findings.allSatisfy({ Set($0.productIDs).isSubset(of: Set(response.productIDs)) }) else {
            throw APIClientError.invalidResponse
        }

        if let verification = response.ingredientVerification {
            _ = try verification.validatedRows(for: payload, catalogVersion: response.activeCatalogVersion)
        }
        let usesAIContract = response.ruleVersion == "ai-analysis-v1"
        if usesAIContract, response.productIDs != expectedIDs {
            throw APIClientError.invalidResponse
        }

        switch response.outcome {
        case .known(.unknown):
            guard response.completeness == .known(.incomplete), !response.findings.isEmpty,
                  response.displayLabel == nil,
                  response.findings.allSatisfy({ $0.outcome == .known(.unknown) }) else {
                throw APIClientError.invalidResponse
            }
        case .known(.findings):
            // AN-02 used "findings" for coverage-only results. Preserve those saved records.
            if usesAIContract {
                // A future finding value remains visible as incomplete. Only the
                // literal coverage-only shape belongs under the "unknown" outcome.
                guard response.displayLabel == nil,
                      response.findings.contains(where: { $0.outcome != .known(.unknown) }) else {
                    throw APIClientError.invalidResponse
                }
            }
        case .known(.noFindings):
            if usesAIContract, !response.showsNoFindings {
                throw APIClientError.invalidResponse
            }
        case .unknown:
            throw APIClientError.invalidResponse
        }
    }

    /// The IDs of this account's saved records of one kind (the server returns at most 100).
    func listIDs(_ kind: String) async throws -> [String] {
        try checkSession()
        let response = try await client.get(["api", "v1", "users", identity.uid, kind], as: PrivateIDList.self)
        try checkSession()
        guard response.contractVersion == 1,
              response.records.allSatisfy({ $0.ownerUID == identity.uid }) else { throw APIClientError.invalidResponse }
        return response.records.map(\.id)
    }

    func delete(_ kind: String, id: String) async throws {
        try checkSession()
        let response = try await client.delete(path(kind, id), as: PrivateDeleteResponse.self)
        try checkSession()
        guard response.contractVersion == 1, response.deleted, response.id == id else { throw APIClientError.invalidResponse }
    }

    private func path(_ kind: String, _ id: String) -> [String] {
        ["api", "v1", "users", identity.uid, kind, id]
    }

    private func validated<Value>(_ response: PrivateResponse<Value>, id: String) throws -> Value {
        try checkSession()
        guard response.contractVersion == 1, response.record.ownerUID == identity.uid,
              response.record.id == id else { throw APIClientError.invalidResponse }
        return response.record.data
    }
}

enum AccountDataValidation {
    static func profile(_ value: SkinProfile) throws {
        guard value.schemaVersion == 1 else { throw APIClientError.invalidResponse }
    }

    /// One month of the journal: every entry belongs to that month, once per day, and follows the entry rules.
    static func journal(_ value: JournalMonthDocument) throws {
        guard value.schemaVersion == 1,
              JournalDay(key: value.month + "-01") != nil, value.month.count == 7,
              !value.entries.isEmpty, value.entries.count <= 31,
              Set(value.entries.map(\.day)).count == value.entries.count,
              value.entries.allSatisfy({ $0.day.monthKey == value.month && $0.validationErrors.isEmpty })
        else { throw APIClientError.invalidResponse }
    }

    static func routines(_ value: RoutineStorageDocument) throws {
        guard value.schemaVersion == 1,
              Set(value.routines.map(\.id)).count == value.routines.count,
              value.routines.allSatisfy({ routine in
                  !routine.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                  routine.steps.count <= RoutineEditor.maximumSteps &&
                  Set(routine.steps.map(\.id)).count == routine.steps.count &&
                  routine.steps.enumerated().allSatisfy { $0.element.stepNumber == $0.offset + 1 }
              }) else { throw APIClientError.invalidResponse }
    }
}
