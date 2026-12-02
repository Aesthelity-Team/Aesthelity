import Foundation
import Testing
@testable import Aesthelity

struct LibraryIntegrationTests {
    @Test func manualIdentityAndSnapshotSurviveReopening() throws {
        let id = UUID()
        let product = ProductDetailItem(id: id, title: "Custom cleanser", subtitle: "Gentle", brand: "Test", category: .cleanser,
                                        ingredients: ["Water"], ingredientListStatus: .partial)
        let snapshot = try JSONDecoder().decode(LibrarySnapshot.self, from: JSONEncoder().encode(LibrarySnapshot(product)))
        #expect(snapshot.detail.libraryID == id.uuidString)
        #expect(snapshot.detail.ingredients == ["Water"])
        #expect(snapshot.detail.ingredientListStatus == .partial)
        #expect(snapshot.detail.category == .cleanser)
    }

    @MainActor @Test func deleteUsesAuthenticatedRequestAndDecodesResult() async throws {
        let client = try AuthenticatedAPIClient(baseURL: URL(string: "https://example.com")!, token: { "test-token" }) { request in
            #expect(request.httpMethod == "DELETE")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-token")
            #expect(request.httpBody == nil)
            return (Data(#"{"contractVersion":1,"saved":false}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let response = try await client.delete(["api", "v1", "users", "alice", "library", "cleanser"], as: LibraryDeleteResponse.self)
        #expect(!response.saved)
    }

    @MainActor @Test func recognizesLibraryLimitAndDuplicateErrors() async throws {
        for (status, code, expected) in [(400, "LIBRARY_LIMIT_EXCEEDED", APIClientError.libraryLimit), (409, "ALREADY_SAVED", .alreadySaved)] {
            let client = try AuthenticatedAPIClient(baseURL: URL(string: "https://example.com")!, token: { "test-token" }) { request in
                (Data("{\"error\":{\"code\":\"\(code)\"}}".utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
            do {
                let _ = try await client.get(["library"], as: LibraryListResponse.self)
                Issue.record("Expected error")
            } catch { #expect(error as? APIClientError == expected) }
        }
    }
    @MainActor @Test func discardsLibraryResponseAfterAccountSwitch() async throws {
        let alice = AccountIdentity(uid: "alice", session: "one")
        var current: AccountIdentity? = alice
        let api = try AccountDataAPI(baseURL: URL(string: "https://example.com")!, identity: alice,
                                     currentIdentity: { current }, token: { "test-token" }, transport: { request in
            current = AccountIdentity(uid: "bob", session: "two")
            return (Data(#"{"contractVersion":1,"records":[]}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        do {
            _ = try await api.libraryRecords()
            Issue.record("A previous account's response must be discarded")
        } catch { #expect(error as? APIClientError == .signInRequired) }
    }

}
