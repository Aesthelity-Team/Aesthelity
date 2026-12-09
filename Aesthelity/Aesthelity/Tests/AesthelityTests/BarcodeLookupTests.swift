import Foundation
import Testing
@testable import Aesthelity

@MainActor
struct BarcodeLookupTests {
    private let upc = "036000291452"
    private let key = "00036000291452"
    private let identity = AccountIdentity(uid: "test-user", session: "test-session")

    @Test func checkDigitAndLeadingZerosAreValidated() {
        #expect(RetailBarcode.key(for: upc) == key)
        #expect(RetailBarcode.key(for: "0036000291452") == key)
        #expect(RetailBarcode.key(for: "036000291451") == nil)
        #expect(RetailBarcode.key(for: "036-000291452") == nil)
    }

    @Test func lookupReturnsExactProductAndKeepsPartialCoverage() async throws {
        let transport = BarcodeTransport()
        transport.body = response("matched", product: product("complete"))
        let api = try makeAPI(transport)
        let complete = try await api.barcodeMatch(key: key)
        guard case .product(let matchedProduct) = complete else {
            Issue.record("Expected a matching catalog product")
            return
        }
        #expect(matchedProduct.id == "test-product")
        #expect(matchedProduct.ingredientListStatus == .complete)

        transport.body = response("partial", product: product("partial"))
        let partial = try await api.barcodeMatch(key: key)
        guard case .product(let partialProduct) = partial else {
            Issue.record("Expected a partial catalog product")
            return
        }
        #expect(partialProduct.ingredientListStatus == .partial)
        #expect(transport.requests.count == 2)
        #expect(transport.requests.allSatisfy {
            $0.httpMethod == "GET" && $0.url?.path == "/api/v1/barcodes/\(key)" && $0.httpBody == nil
        })
    }

    @Test func lookupHandlesMissingAmbiguousAndFailedResults() async throws {
        let transport = BarcodeTransport()
        let api = try makeAPI(transport)
        transport.body = response("missing")
        #expect(try await api.barcodeMatch(key: key) == .missing)
        transport.body = response("ambiguous")
        #expect(try await api.barcodeMatch(key: key) == .ambiguous)
        transport.status = 503
        await #expect(throws: APIClientError.server(503)) { try await api.barcodeMatch(key: key) }
    }

    @Test func detectedCodeProducesProductOrClearLookupFailure() async throws {
        let transport = BarcodeTransport()
        transport.body = response("matched", product: product("complete"))
        let api = try makeAPI(transport)
        let attempt = BarcodeLookupAttempt { try await api.barcodeMatch(key: $0) }

        #expect(attempt.submit(upc))
        #expect(attempt.state == .lookingUp)
        #expect(!attempt.submit(upc))
        try await waitForResult(attempt)
        guard case .result(.product(let product)) = attempt.state else {
            Issue.record("Expected the matching product to be available to the scanner")
            return
        }
        #expect(product.name == "Test product")
        #expect(transport.requests.count == 1)

        attempt.reset()
        transport.status = 503
        #expect(attempt.submit(upc))
        try await waitForResult(attempt)
        guard case .unavailable(let message) = attempt.state else {
            Issue.record("Expected an actionable lookup failure")
            return
        }
        #expect(message.contains("Barcode lookup failed"))
    }

    private func waitForResult(_ attempt: BarcodeLookupAttempt) async throws {
        for _ in 0..<100 where attempt.state == .lookingUp {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func makeAPI(_ transport: BarcodeTransport) throws -> AccountDataAPI {
        let baseURL = try #require(URL(string: "https://example.invalid"))
        return try AccountDataAPI(
            baseURL: baseURL,
            identity: identity,
            currentIdentity: { identity },
            token: { "test-token" },
            transport: transport.send
        )
    }

    private func product(_ coverage: String) -> [String: Any] {
        [
            "id": "test-product", "name": "Test product", "brand": "Test brand",
            "category": "cleanser", "subtype": "gel", "isFictional": false,
            "ingredients": ["Water"], "ingredientListStatus": coverage,
            "sourceUrl": "", "sourceRef": "", "verifiedOn": "",
            "provenance": ["kind": "test", "verificationMethod": "test", "note": ""]
        ]
    }

    private func response(_ status: String, product: [String: Any]? = nil) -> [String: Any] {
        var value: [String: Any] = ["contractVersion": 1, "barcodeKey": key, "status": status]
        if let product { value["product"] = product }
        return value
    }
}

@MainActor
private final class BarcodeTransport {
    var requests: [URLRequest] = []
    var body: [String: Any] = [:]
    var status = 200

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        guard request.httpMethod == "GET",
              request.url?.path == "/api/v1/barcodes/00036000291452",
              request.httpBody == nil else {
            Issue.record("Unexpected catalog or account request: \(request)")
            throw APIClientError.invalidResponse
        }
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        return (try JSONSerialization.data(withJSONObject: body), response)
    }
}
