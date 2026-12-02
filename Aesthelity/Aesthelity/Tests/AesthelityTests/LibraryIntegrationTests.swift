import Foundation
import Testing
@testable import Aesthelity

struct LibraryIntegrationTests {
    @Test func manualIdentityAndSnapshotSurviveReopening() throws {
        let id = UUID()
        let product = ProductDetailItem(id: id, title: "Custom cleanser", subtitle: "Gentle", brand: "Test", category: .cleanser,
                                        ingredients: ["Water"], ingredientListStatus: .partial)
        let snapshot = try JSONDecoder().decode(LibrarySnapshot.self, from: JSONEncoder().encode(LibrarySnapshot(product)))
        #expect(snapshot.detail(id: id.uuidString).libraryID == id.uuidString)
        #expect(snapshot.detail(id: id.uuidString).ingredients == ["Water"])
        #expect(snapshot.detail(id: id.uuidString).ingredientListStatus == .partial)
        #expect(snapshot.detail(id: id.uuidString).category == .cleanser)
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

    @Test func minimalSnapshotUsesTopLevelID() throws {
        let data = Data(#"{"contractVersion":1,"records":[{"id":"canonical-id","ownerUID":"alice","data":{"name":"Old save"}},{"id":"correct-id","ownerUID":"alice","data":{"productID":"wrong-id","sourceType":"catalog","name":"Another"}}]}"#.utf8)
        let response = try JSONDecoder().decode(LibraryListResponse.self, from: data)
        #expect(response.records[0].detail.libraryID == "canonical-id")
        #expect(response.records[0].detail.title == "Old save")
        #expect(response.records[1].detail.libraryID == "correct-id")
    }

    @MainActor @Test func saveWaitsForStatusAndFailedLoadingCanRetry() async throws {
        var fails = true
        var writes = 0
        let identity = AccountIdentity(uid: "alice", session: "one")
        let api = try AccountDataAPI(baseURL: URL(string: "https://example.com")!, identity: identity,
            currentIdentity: { identity }, token: { "test-token" }, transport: { request in
                if request.httpMethod != "GET" { writes += 1 }
                return (Data(#"{"contractVersion":1,"records":[]}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: fails ? 503 : 200, httpVersion: nil, headerFields: nil)!)
            })
        let store = LibraryStore(apiFactory: { api }, observeSession: false)
        let product = ProductDetailItem(title: "Test", subtitle: "")
        #expect(!store.canModify)
        await store.toggle(product)
        #expect(writes == 0)
        await store.reload()
        #expect(!store.canModify)
        #expect(store.message != nil)
        fails = false
        await store.reload()
        #expect(store.canModify)
        #expect(store.message == nil)
    }

    @MainActor @Test func manualSnapshotAndEditsKeepUUIDAndDeletionPersists() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("products.json")
        let store = ManualProductStore(fileURL: url)
        var product = ManualProduct(name: "Original", rawIngredientList: "Water", ingredients: [])
        let id = product.id
        try store.save(product)
        product.name = "Edited"
        try store.save(product)
        #expect(store.products.count == 1)
        #expect(store.products[0].id == id)
        #expect(ManualProductStore(fileURL: url).products[0].name == "Edited")
        let snapshot = LibrarySnapshot(product.libraryDetail)
        #expect(snapshot.sourceType == "manual")
        #expect(snapshot.productID == id.uuidString)
        try store.delete(id: id)
        #expect(ManualProductStore(fileURL: url).products.isEmpty)
    }

    @MainActor @Test func manualSaveUpdateAndRemoveUseSameUUID() async throws {
        var saved: [String: Any]?
        var methods: [String] = []
        let identity = AccountIdentity(uid: "alice", session: "one")
        let id = UUID()
        let api = try AccountDataAPI(baseURL: URL(string: "https://example.com")!, identity: identity,
            currentIdentity: { identity }, token: { "test-token" }, transport: { request in
                let method = request.httpMethod!
                methods.append(method)
                var body: [String: Any] = ["contractVersion": 1]
                if method == "PUT" {
                    #expect(request.url!.lastPathComponent == id.uuidString)
                    let envelope = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
                    let snapshot = envelope["data"] as! [String: Any]
                    #expect(snapshot["sourceType"] as? String == "manual")
                    #expect(snapshot["productID"] as? String == id.uuidString)
                    #expect(snapshot["ingredients"] as? [String] == ["Water"])
                    saved = ["id": id.uuidString, "ownerUID": "alice", "data": snapshot]
                    body["record"] = saved!
                } else if method == "DELETE" {
                    #expect(request.url!.lastPathComponent == id.uuidString)
                    saved = nil
                    body["saved"] = false
                } else { body["records"] = saved.map { [$0] } ?? [] }
                return (try JSONSerialization.data(withJSONObject: body), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            })
        let store = LibraryStore(apiFactory: { api }, observeSession: false)
        var product = ProductDetailItem(id: id, title: "Manual", subtitle: "", ingredients: ["Water"])
        await store.reload()
        await store.toggle(product)
        #expect(store.contains(product))
        product.title = "Edited"
        await store.replaceSaved(product)
        #expect(store.records.first?.detail.title == "Edited")
        await store.toggle(product)
        #expect(store.records.isEmpty)
        #expect(methods == ["GET", "PUT", "GET", "PUT", "GET", "DELETE", "GET"])
    }

    @MainActor @Test func failedManualDeletionPreservesMemoryAndArchive() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let backup = directory.appendingPathExtension("backup")
        defer {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: backup)
        }
        let url = directory.appendingPathComponent("products.json")
        let store = ManualProductStore(fileURL: url)
        let product = ManualProduct(name: "Keep me", rawIngredientList: "Water", ingredients: [])
        try store.save(product)
        try FileManager.default.moveItem(at: directory, to: backup)
        try Data("block writes".utf8).write(to: directory)
        #expect(throws: (any Error).self) { try store.delete(id: product.id) }
        #expect(store.products == [product])
        #expect(ManualProductStore(fileURL: backup.appendingPathComponent("products.json")).products == [product])
    }

}
