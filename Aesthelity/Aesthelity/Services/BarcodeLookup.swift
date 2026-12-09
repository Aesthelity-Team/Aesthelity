import Combine
import Foundation

enum RetailBarcode {
    static func key(for text: String) -> String? {
        let digits = text.utf8
        guard (12...14).contains(digits.count), digits.allSatisfy({ (48...57).contains($0) }) else {
            return nil
        }
        let sum = digits.reversed().enumerated().reduce(0) { total, digit in
            total + Int(digit.element - 48) * (digit.offset.isMultiple(of: 2) ? 1 : 3)
        }
        guard sum.isMultiple(of: 10) else { return nil }
        // iOS can report a UPC-A symbol as its equivalent 13-digit EAN-13
        // value with a leading zero. Keep the 12 digits printed on the pack.
        if digits.count == 13, text.first == "0" { return String(text.dropFirst()) }
        return text
    }
}

enum BarcodeMatch: Equatable {
    case product(DemoProduct)
    case missing, ambiguous
}

struct BarcodeLookupResponse: Decodable {
    enum Status: String, Decodable { case matched, partial, missing, ambiguous }

    let contractVersion: Int
    let barcodeKey: String
    let status: Status
    let product: DemoProduct?

    func match(for key: String) throws -> BarcodeMatch {
        guard contractVersion == 1, barcodeKey == key else { throw APIClientError.invalidResponse }
        switch status {
        case .matched, .partial:
            guard let product, !product.isFictional, !product.id.isEmpty, !product.name.isEmpty,
                  (product.ingredientListStatus == .complete) == (status == .matched),
                  !product.ingredients.isEmpty || product.ingredientListStatus == .unavailable else {
                throw APIClientError.invalidResponse
            }
            return .product(product)
        case .missing, .ambiguous:
            guard product == nil else { throw APIClientError.invalidResponse }
            return status == .missing ? .missing : .ambiguous
        }
    }
}

@MainActor
final class BarcodeLookup {
    static let shared = BarcodeLookup()

    private struct CachedMatch {
        let key: String
        let scope: String
        let expires: Date
        let product: DemoProduct
    }

    private var cachedMatch: CachedMatch?

    func match(for key: String) async throws -> BarcodeMatch {
        let url = try ProtectedAPIConfiguration.baseURL()
        #if !targetEnvironment(simulator)
        guard url.scheme?.lowercased() == "https" else { throw APIClientError.configuration }
        #endif
        guard let identity = AccountIdentity.current() else { throw APIClientError.signInRequired }
        let scope = url.absoluteString + "|" + identity.session
        if let cachedMatch, cachedMatch.scope == scope, cachedMatch.key == key, cachedMatch.expires > Date() {
            return .product(cachedMatch.product)
        }
        if cachedMatch?.scope != scope { cachedMatch = nil }

        let result = try await AccountDataAPI(baseURL: url, identity: identity).barcodeMatch(key: key)
        if case .product(let product) = result {
            cachedMatch = CachedMatch(key: key, scope: scope, expires: Date().addingTimeInterval(300), product: product)
        }
        return result
    }
}

@MainActor
final class BarcodeLookupAttempt: ObservableObject {
    enum State: Equatable {
        case ready, lookingUp, invalid
        case result(BarcodeMatch)
        case unavailable(String)
    }

    @Published private(set) var state: State = .ready
    private let lookup: (String) async throws -> BarcodeMatch
    private var task: Task<Void, Never>?

    init(lookup: @escaping (String) async throws -> BarcodeMatch = { key in
        try await BarcodeLookup.shared.match(for: key)
    }) {
        self.lookup = lookup
    }

    /// Called on the main actor by both metadata callbacks and the manual form.
    @discardableResult
    func submit(_ text: String) -> Bool {
        guard state == .ready else { return false }
        guard let key = RetailBarcode.key(for: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            state = .invalid
            return true
        }
        state = .lookingUp
        task = Task { [weak self, lookup] in
            do {
                let result = try await lookup(key)
                try Task.checkCancellation()
                self?.state = .result(result)
            } catch {
                guard !Task.isCancelled else { return }
                let message: String
                switch error as? APIClientError {
                case .signInRequired: message = "Sign in to your QA account, then try again."
                case .forbidden: message = "Your account cannot access barcode lookup. Check your QA access and try again."
                case .configuration: message = "Barcode lookup is unavailable in this build. Scan the ingredient label or enter the product manually."
                default: message = "Barcode lookup is unavailable. Check your connection and try again."
                }
                self?.state = .unavailable(message)
            }
        }
        return true
    }

    func reset() {
        task?.cancel()
        task = nil
        state = .ready
    }
}
