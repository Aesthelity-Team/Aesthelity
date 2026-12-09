import Foundation
import Testing
@testable import Aesthelity

@MainActor
struct BarcodeLookupTests {
    private let upc = "036000291452"
    private let key = "00036000291452"
    private let identity = AccountIdentity(uid: "test-user", session: "test-session")

    @Test func checkDigitAndLeadingZeros() {
        #expect(RetailBarcode.key(for: upc) == key)
        #expect(RetailBarcode.key(for: "0036000291452") == key)
        #expect(RetailBarcode.key(for: "4006381333931") == "04006381333931")
        #expect(RetailBarcode.key(for: "036000291451") == nil)
        #expect(RetailBarcode.key(for: "０36000291452") == nil)
        #expect(RetailBarcode.key(for: "036-000291452") == nil)
    }

    @Test func exactAndPartialMatchPreserveIdentityAndCoverage() async throws {
        for (status, coverage) in [("matched", "complete"), ("partial", "partial"), ("partial", "unavailable")] {
            let transport = BarcodeTransport()
            transport.body = response(status, product: product(coverage))
            let result = try await makeAPI(transport).barcodeMatch(key: key)
            guard case .product(let row) = result else {
                Issue.record("Expected a catalog product")
                return
            }
            let detail = ProductDetailItem(demoProduct: row)
            #expect(detail.catalogId == "isolated-test-product")
            #expect(detail.libraryID == "isolated-test-product")
            #expect(detail.ingredientListStatus.rawValue == coverage)
            #expect(transport.requests.count == 1)
        }
    }

    @Test func missingAmbiguousAndUnavailableUseOnlyDedicatedGet() async throws {
        let transport = BarcodeTransport()
        let api = try makeAPI(transport)
        transport.body = response("missing")
        #expect(try await api.barcodeMatch(key: key) == .missing)
        transport.body = response("ambiguous")
        #expect(try await api.barcodeMatch(key: key) == .ambiguous)
        transport.status = 503
        await #expect(throws: APIClientError.server(503)) { try await api.barcodeMatch(key: key) }
        transport.error = URLError(.notConnectedToInternet)
        await #expect(throws: APIClientError.unavailable) { try await api.barcodeMatch(key: key) }
        #expect(transport.requests.count == 4)
        #expect(transport.requests.allSatisfy {
            $0.httpMethod == "GET" && $0.url?.path == "/api/v1/barcodes/\(key)"
                && $0.httpBody == nil && $0.value(forHTTPHeaderField: "Authorization") == "Bearer test-token"
        })
    }

    @Test func repeatedCallbacksAndExplicitRescan() async throws {
        let transport = BarcodeTransport()
        transport.body = response("missing")
        let api = try makeAPI(transport)
        let attempt = BarcodeLookupAttempt { try await api.barcodeMatch(key: $0) }

        #expect(attempt.submit(upc))
        #expect(attempt.state == .lookingUp)
        #expect(!attempt.submit("0036000291452"))
        try await waitForResult(attempt)
        #expect(attempt.state == .result(.missing))
        #expect(!attempt.submit(upc))
        #expect(transport.requests.count == 1)

        attempt.reset()
        #expect(attempt.submit("036000291451"))
        #expect(attempt.state == .invalid)
        #expect(transport.requests.count == 1)

        attempt.reset()
        transport.error = URLError(.notConnectedToInternet)
        #expect(attempt.submit(upc))
        try await waitForResult(attempt)
        guard case .unavailable = attempt.state else {
            Issue.record("Expected actionable network failure")
            return
        }
        #expect(transport.requests.count == 2)
    }

    private func waitForResult(_ attempt: BarcodeLookupAttempt) async throws {
        for _ in 0..<100 where attempt.state == .lookingUp {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func makeAPI(_ transport: BarcodeTransport) throws -> AccountDataAPI {
        var base = URLComponents()
        base.scheme = "https"
        base.host = "example.invalid"
        return try AccountDataAPI(
            baseURL: #require(base.url), identity: identity,
            currentIdentity: { identity }, token: { "test-token" }, transport: transport.send
        )
    }

    private func product(_ coverage: String) -> [String: Any] {
        [
            "id": "isolated-test-product", "name": "Test product", "brand": "Test brand",
            "category": "cleanser", "subtype": "gel", "isFictional": false,
            "ingredients": coverage == "unavailable" ? [] : ["Water"], "ingredientListStatus": coverage,
            "sourceUrl": "", "sourceRef": "", "verifiedOn": "",
            "provenance": ["kind": "test", "verificationMethod": "test", "note": ""]
        ]
    }

    private func response(_ status: String, product: [String: Any]? = nil) -> [String: Any] {
        var body: [String: Any] = ["contractVersion": 1, "barcodeKey": key, "status": status]
        if let product { body["product"] = product }
        return body
    }
}

@MainActor
private final class BarcodeTransport {
    var requests: [URLRequest] = []
    var body: [String: Any] = [:]
    var status = 200
    var error: Error?

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        guard request.httpMethod == "GET",
              request.url?.path == "/api/v1/barcodes/00036000291452",
              request.httpBody == nil else {
            Issue.record("Unexpected catalog, account or write request: \(request)")
            throw APIClientError.invalidResponse
        }
        if let error { throw error }
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        return (try JSONSerialization.data(withJSONObject: body), response)
    }
}
