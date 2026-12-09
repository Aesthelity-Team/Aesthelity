import Foundation
import Testing
@testable import Aesthelity

struct IngredientResolveAPITests {
    @Test func persistRequestBodyIncludesProductIdAndPersistFlag() throws {
        let request = IngredientResolveRequest(
            ingredients: ["Water", "Niacinimide"],
            ai: true,
            productID: "A1B2C3D4-E5F6-7890-ABCD-EF1234567890",
            persist: true,
            sourceType: "manual",
            format: "analysis-input",
            listStatus: "complete"
        )
        let data = try JSONEncoder().encode(request)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["contractVersion"] as? Int == 1)
        #expect(object["ai"] as? Bool == true)
        #expect(object["persist"] as? Bool == true)
        #expect(object["productID"] as? String == "A1B2C3D4-E5F6-7890-ABCD-EF1234567890")
        #expect(object["sourceType"] as? String == "manual")
        #expect(object["format"] as? String == "analysis-input")
        #expect(object["listStatus"] as? String == "complete")
        #expect(object["ingredients"] as? [String] == ["Water", "Niacinimide"])
    }

    @Test func mapsConfirmedTentativeUnknownAndCoverageAlignedRows() throws {
        let payload = """
        {
          "contractVersion": 1,
          "status": "ok",
          "coverage": "partial",
          "ingredients": [
            {
              "index": 0,
              "originalText": "Aqua",
              "status": "identified",
              "mapping": "confirmed",
              "ingredientID": "water",
              "suggestedID": null,
              "candidateIDs": [],
              "normalizedName": "Water",
              "bestGuess": null,
              "explanation": "approved",
              "canonicalName": "Water"
            },
            {
              "index": 1,
              "originalText": "isobutyl mystery",
              "status": "tentative",
              "mapping": "uncertain",
              "ingredientID": null,
              "suggestedID": "4-isobutylresorcinol",
              "candidateIDs": [],
              "normalizedName": null,
              "bestGuess": "4-ISOBUTYLRESORCINOL",
              "explanation": "reference only",
              "canonicalName": "4-ISOBUTYLRESORCINOL"
            },
            {
              "index": 2,
              "originalText": "maybe niacinamide?",
              "status": "tentative",
              "mapping": "uncertain",
              "ingredientID": null,
              "suggestedID": null,
              "candidateIDs": [],
              "normalizedName": null,
              "bestGuess": "Niacinamide",
              "explanation": "uncertain OCR",
              "canonicalName": null
            },
            {
              "index": 3,
              "originalText": "blurred txt",
              "status": "unknown",
              "mapping": "unmatched",
              "ingredientID": null,
              "suggestedID": null,
              "candidateIDs": [],
              "normalizedName": null,
              "bestGuess": null,
              "explanation": "gibberish",
              "reason": "gibberish",
              "canonicalName": null
            }
          ]
        }
        """
        let response = try JSONDecoder().decode(IngredientResolveResponse.self, from: Data(payload.utf8))
        #expect(response.coverage == "partial")
        let rows = response.ingredients.map { $0.asNormalizedIngredient() }
        #expect(rows[0].status == .matched(ingredientID: "water"))
        #expect(rows[0].warning == nil)
        #expect(rows[1].status == .uncertain(suggestedID: "4-isobutylresorcinol"))
        #expect(rows[1].warning?.message.contains("Best guess") == true)
        #expect(rows[2].status == .unmatched)
        #expect(rows[2].warning?.message.contains("Niacinamide") == true)
        #expect(rows[3].status == .unmatched)
        #expect(rows[3].warning?.message.contains("gibberish") == true)
    }

    @Test func failedResolvePayloadStillDecodesFullList() throws {
        let payload = """
        {
          "contractVersion": 1,
          "status": "failed",
          "failureCode": "provider_unavailable",
          "coverage": "unknown",
          "ingredients": [
            {
              "index": 0,
              "originalText": "Aqua",
              "status": "unknown",
              "mapping": "unmatched",
              "reason": "ai-unavailable",
              "explanation": "ai-unavailable"
            }
          ]
        }
        """
        let response = try JSONDecoder().decode(IngredientResolveResponse.self, from: Data(payload.utf8))
        #expect(response.status == "failed")
        #expect(response.failureCode == "provider_unavailable")
        #expect(response.coverage == "unknown")
        #expect(response.ingredients[0].asNormalizedIngredient().status == .unmatched)
    }
}

@MainActor
struct ManualProductSavingTests {
    private struct WriteFailure: Error {}

    private func product() -> ManualProduct {
        ManualProduct(name: "My serum", brand: "My brand", category: .serum,
            rawIngredientList: "Aqua, mystery",
            ingredients: [
                NormalizedIngredient(originalText: "Aqua", status: .matched(ingredientID: "water"), warning: nil),
                NormalizedIngredient(originalText: "mystery", status: .matched(ingredientID: "retinol"), warning: nil)
            ])
    }

    private func row(_ index: Int, _ text: String, mapping: String = "unmatched", id: String? = nil) -> IngredientResolveRow {
        IngredientResolveRow(index: index, originalText: text, status: mapping == "confirmed" ? "identified" : "unknown",
            mapping: mapping, ingredientID: id, suggestedID: nil, candidateIDs: [], normalizedName: nil,
            bestGuess: nil, explanation: "Latest Save result", reason: nil, canonicalName: nil)
    }

    private func response(_ product: ManualProduct, rows: [IngredientResolveRow]? = nil,
                          coverage: String = "partial", status: String = "ok",
                          path: String? = "correct", version: Int = 1) -> IngredientResolveResponse {
        IngredientResolveResponse(contractVersion: version, status: status, coverage: coverage,
            failureCode: status == "failed" ? "provider_unavailable" : nil, providerStatus: nil,
            ingredients: rows ?? [row(1, "mystery"), row(0, "Aqua", mapping: "confirmed", id: "water")],
            persisted: path.map { .init(productPath: $0 == "correct" ? "productIngredients/\(product.id.uuidString)" : $0) })
    }

    @Test func savesAndReloadsLatestCloudRowsPreservingProductIdentityAndLabel() async throws {
        let reviewed = product()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("products.json")
        let store = ManualProductStore(fileURL: file)
        var calls = 0
        let result = await ManualProductSaving.save(reviewed, coverage: "complete", persist: {
            calls += 1
            return response(reviewed)
        }, writeLocal: { try store.save($0) })
        let saved = try #require(ManualProductStore(fileURL: file).products.first)
        #expect(calls == 1)
        #expect(saved == result.product)
        #expect(saved.id == reviewed.id)
        #expect(saved.name == reviewed.name && saved.brand == reviewed.brand)
        #expect(saved.category == reviewed.category && saved.source == reviewed.source)
        #expect(saved.rawIngredientList == reviewed.rawIngredientList && saved.schemaVersion == reviewed.schemaVersion)
        #expect(saved.ingredients.map(\.originalText) == ["Aqua", "mystery"])
        #expect(saved.ingredients[1].mapping == .unmatched)
        #expect(result.coverage == "partial")
        #expect(result.note?.contains("Matching changed") == true)
        #expect(result.error == nil && !result.shouldDismiss)
    }

    @Test func unchangedSuccessfulSaveDismisses() async {
        let reviewed = product()
        let payload = response(reviewed, rows: [row(0, "Aqua", mapping: "confirmed", id: "water"),
                                              row(1, "mystery", mapping: "confirmed", id: "retinol")], coverage: "complete")
        var stored: ManualProduct?
        let result = await ManualProductSaving.save(reviewed, coverage: "complete", persist: { payload }, writeLocal: { stored = $0 })
        #expect(stored == reviewed)
        #expect(result.shouldDismiss)
    }

    @Test func tentativeSaveWithoutCatalogIDRemainsUnresolved() async {
        let reviewed = product()
        let tentative = IngredientResolveRow(index: 1, originalText: "mystery", status: "tentative",
            mapping: "uncertain", ingredientID: nil, suggestedID: nil, candidateIDs: [], normalizedName: nil,
            bestGuess: "Retinol", explanation: "Not confirmed", reason: nil, canonicalName: nil)
        var stored: ManualProduct?
        let result = await ManualProductSaving.save(reviewed, coverage: "complete", persist: {
            response(reviewed, rows: [row(0, "Aqua", mapping: "confirmed", id: "water"), tentative])
        }, writeLocal: { stored = $0 })
        #expect(stored?.ingredients[1].ingredientID == nil)
        #expect(stored?.ingredients[1].warning?.message.contains("Best guess: Retinol") == true)
        #expect(result.coverage == "partial" && result.error == nil)
        #expect(result.note?.contains("latest saved matches") == true)
    }

    @Test func duplicateLabelEntriesRemainSeparateAndOrdered() async {
        var reviewed = product()
        reviewed.ingredients = [reviewed.ingredients[0], reviewed.ingredients[0]]
        reviewed.rawIngredientList = "Aqua, Aqua"
        let payload = response(reviewed, rows: [row(1, "Aqua"), row(0, "Aqua", mapping: "confirmed", id: "water")])
        var stored: ManualProduct?
        let result = await ManualProductSaving.save(reviewed, coverage: "complete", persist: { payload }, writeLocal: { stored = $0 })
        #expect(stored?.ingredients.count == 2)
        #expect(stored?.ingredients[0].mapping == .confirmed && stored?.ingredients[1].mapping == .unmatched)
        #expect(stored?.rawIngredientList == "Aqua, Aqua" && result.coverage == "partial")
    }

    @Test func failedCloudRequestSavesReviewedCopyAndOffersRetry() async {
        let reviewed = product()
        var stored: ManualProduct?
        let result = await ManualProductSaving.save(reviewed, coverage: "complete", persist: {
            throw URLError(.notConnectedToInternet)
        }, writeLocal: { stored = $0 })
        #expect(stored == reviewed && result.product == reviewed)
        #expect(result.coverage == "complete")
        #expect(result.note?.contains("Cloud save could not be confirmed") == true)
        #expect(result.error == nil && !result.shouldDismiss)
    }

    @Test func failedMatchingWithoutPersistenceReceiptKeepsReviewedCopy() async {
        let reviewed = product()
        var stored: ManualProduct?
        let result = await ManualProductSaving.save(reviewed, coverage: "complete", persist: {
            response(reviewed, rows: [row(1, "mystery"), row(0, "Aqua")],
                     coverage: "unknown", status: "failed", path: nil)
        }, writeLocal: { stored = $0 })
        #expect(stored == reviewed)
        #expect(result.coverage == "complete")
        #expect(result.note != nil && !result.shouldDismiss)
    }

    @Test func failedMatchingWithValidReceiptSavesAndReloadsPersistedUnresolvedRows() async throws {
        let reviewed = product()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("products.json")
        let store = ManualProductStore(fileURL: file)
        let result = await ManualProductSaving.save(reviewed, coverage: "complete", persist: {
            response(reviewed, rows: [row(1, "mystery"), row(0, "Aqua")],
                     coverage: "unknown", status: "failed")
        }, writeLocal: { try store.save($0) })
        let saved = try #require(ManualProductStore(fileURL: file).products.first)
        #expect(saved == result.product)
        #expect(saved.id == reviewed.id && saved.rawIngredientList == reviewed.rawIngredientList)
        #expect(saved.name == reviewed.name && saved.brand == reviewed.brand && saved.category == reviewed.category)
        #expect(saved.ingredients.map(\.originalText) == ["Aqua", "mystery"])
        #expect(saved.ingredients.allSatisfy { $0.mapping == .unmatched && $0.ingredientID == nil })
        #expect(result.coverage == "unknown")
        #expect(result.note?.contains("Ingredient matching failed") == true)
        #expect(result.note?.contains("on this device and to the cloud") == true)
        #expect(result.note?.contains("could not be confirmed") == false)
        #expect(result.error == nil && !result.shouldDismiss)
    }

    @Test(arguments: ["wrong-receipt", "missing-row", "wrong-text", "wrong-coverage", "confirmed-row"])
    func failedMatchingStillRequiresValidPersistenceAndUnresolvedRows(_ problem: String) async {
        let reviewed = product()
        var rows = [row(0, "Aqua"), row(1, "mystery")]
        switch problem {
        case "missing-row": rows.removeLast()
        case "wrong-text": rows[0] = row(0, "Changed")
        case "confirmed-row": rows[0] = row(0, "Aqua", mapping: "confirmed", id: "water")
        default: break
        }
        let payload = response(reviewed, rows: rows,
            coverage: problem == "wrong-coverage" ? "complete" : (problem == "confirmed-row" ? "partial" : "unknown"),
            status: "failed", path: problem == "wrong-receipt" ? "productIngredients/other" : "correct")
        var stored: ManualProduct?
        let result = await ManualProductSaving.save(reviewed, coverage: "complete", persist: { payload }, writeLocal: { stored = $0 })
        #expect(stored == reviewed && result.coverage == "complete")
        #expect(result.note?.contains("Cloud save could not be confirmed") == true)
    }

    @Test func deviceFailureAfterPersistedMatchingFailureRetainsUnresolvedRowsForRetry() async {
        let reviewed = product()
        let payload = response(reviewed, rows: [row(0, "Aqua"), row(1, "mystery")],
                               coverage: "unknown", status: "failed")
        let result = await ManualProductSaving.save(reviewed, coverage: "complete", persist: { payload },
                                                    writeLocal: { _ in throw WriteFailure() })
        #expect(result.product.ingredients.allSatisfy { $0.mapping == .unmatched })
        #expect(result.coverage == "unknown")
        #expect(result.error?.contains("Ingredient matching failed") == true)
        #expect(result.error?.contains("saved to the cloud") == true && !result.shouldDismiss)
        var retried: ManualProduct?
        let retry = await ManualProductSaving.save(result.product, coverage: result.coverage,
            persist: { payload }, writeLocal: { retried = $0 })
        #expect(retried == result.product && retry.coverage == "unknown")
        #expect(retry.note?.contains("Ingredient matching failed") == true && !retry.shouldDismiss)
    }

    @Test(arguments: ["missing-row", "duplicate-index", "negative-index", "wrong-text", "wrong-path",
                      "no-receipt", "bad-coverage", "bad-version", "bad-mapping", "bad-confirmed-id"])
    func invalidSaveResponseNeverReplacesReviewedCopy(_ problem: String) async {
        let reviewed = product()
        var rows = [row(0, "Aqua", mapping: "confirmed", id: "water"), row(1, "mystery")]
        switch problem {
        case "missing-row": rows.removeLast()
        case "duplicate-index": rows[1] = row(0, "mystery")
        case "negative-index": rows[0] = row(-1, "Aqua", mapping: "confirmed", id: "water")
        case "wrong-text": rows[1] = row(1, "different label")
        case "bad-mapping": rows[1] = row(1, "mystery", mapping: "safe")
        case "bad-confirmed-id": rows[0] = row(0, "Aqua", mapping: "confirmed", id: "INVALID ID")
        default: break
        }
        let payload = response(reviewed, rows: rows, coverage: problem == "bad-coverage" ? "complete" : "partial",
            path: problem == "no-receipt" ? nil : (problem == "wrong-path" ? "productIngredients/another" : "correct"),
            version: problem == "bad-version" ? 2 : 1)
        var stored: ManualProduct?
        let result = await ManualProductSaving.save(reviewed, coverage: "complete", persist: { payload }, writeLocal: { stored = $0 })
        #expect(stored == reviewed && result.coverage == "complete")
        #expect(result.note != nil && !result.shouldDismiss)
    }

    @Test func localWriteFailureAfterCloudSuccessRetainsLatestRowsForRetry() async {
        let reviewed = product()
        var attempted: ManualProduct?
        let result = await ManualProductSaving.save(reviewed, coverage: "complete", persist: { response(reviewed) }, writeLocal: {
            attempted = $0
            throw WriteFailure()
        })
        #expect(attempted == result.product)
        #expect(result.product.ingredients[1].mapping == .unmatched && result.coverage == "partial")
        #expect(result.error?.contains("saved to the cloud") == true)
        #expect(!result.shouldDismiss)
        var retried: ManualProduct?
        let retry = await ManualProductSaving.save(result.product, coverage: result.coverage,
            persist: { response(reviewed) }, writeLocal: { retried = $0 })
        #expect(retried == result.product && retry.shouldDismiss)
    }

    @Test func signedOutSaveUsesOnlyDeviceStorage() async {
        let reviewed = product()
        var stored: ManualProduct?
        let result = await ManualProductSaving.save(reviewed, coverage: "complete", persist: nil, writeLocal: { stored = $0 })
        #expect(stored == reviewed && result.shouldDismiss)
    }

    @Test func failedDeviceWriteKeepsEntriesAndReportsFailure() async {
        let reviewed = product()
        let result = await ManualProductSaving.save(reviewed, coverage: "complete", persist: nil, writeLocal: { _ in throw WriteFailure() })
        #expect(result.product == reviewed && result.coverage == "complete")
        #expect(result.error?.contains("could not be saved on this device") == true)
        #expect(!result.shouldDismiss)
    }

    @Test func cancelledCloudSaveDoesNotWriteLocalCopyOrDismiss() async {
        let reviewed = product()
        var wrote = false
        let result = await ManualProductSaving.save(reviewed, coverage: "complete", persist: {
            throw CancellationError()
        }, writeLocal: { _ in wrote = true })
        #expect(!wrote && result.product == reviewed)
        #expect(result.error?.contains("cancelled") == true && !result.shouldDismiss)
    }
}

struct IngredientIdentityLifecycleTests {
    @Test @MainActor func correctedReferenceAndExcludedRowsSurviveSaveAndReopen() async throws {
        let texts = ["water", "glycern", "4-Isobutylresorcinol", "Questions or comments?"]
        let product = ManualProduct(name: "Lifecycle", rawIngredientList: texts.joined(separator: ", "),
                                    ingredients: texts.map { .init(originalText: $0, status: .unmatched, warning: nil) })
        let json = """
        {"contractVersion":1,"status":"ok","coverage":"complete",
         "persisted":{"productPath":"productIngredients/\(product.id.uuidString)"},
         "ingredients":[
          {"index":0,"originalText":"water","mapping":"confirmed","ingredientID":"water","canonicalName":"Water"},
          {"index":1,"originalText":"glycern","mapping":"confirmed","ingredientID":"glycerin","canonicalName":"Glycerin",
           "source":"approved-catalog","tier":"approved","analysisKnowledge":"available",
           "correction":{"originalText":"glycern","canonicalName":"Glycerin","policy":"unique-one-edit-v1"}},
          {"index":2,"originalText":"4-Isobutylresorcinol","mapping":"confirmed","ingredientID":"4-isobutylresorcinol",
           "canonicalName":"4-ISOBUTYLRESORCINOL","tier":"reference","source":"reference-catalog","analysisKnowledge":"limited"},
          {"index":3,"originalText":"Questions or comments?","mapping":"unmatched","excluded":true,"exclusionReason":"contact-text"}
         ]}
        """
        let response = try JSONDecoder().decode(IngredientResolveResponse.self, from: Data(json.utf8))
        let reviewed = try response.validatedIngredients(for: texts)
        #expect(reviewed.identityCoverage == "complete")
        #expect(reviewed[1].ingredientID == "glycerin")
        #expect(reviewed[1].originalText == "glycern")
        #expect(reviewed[2].ingredientID == "4-isobutylresorcinol")
        #expect(reviewed[2].analysisKnowledge == "limited")
        #expect(reviewed[3].isExcluded && !reviewed[3].needsReview)
        var reopened: ManualProduct?
        let result = await ManualProductSaving.save(product, coverage: "unknown", persist: { response }, writeLocal: {
            reopened = try JSONDecoder().decode(ManualProduct.self, from: JSONEncoder().encode($0))
        })
        let stored = try #require(reopened)
        #expect(result.error == nil && result.coverage == "complete")
        #expect(stored.ingredients == reviewed)
        #expect(!stored.listAttestedComplete)
        #expect(stored.ingredients[1].correction?.policy == "unique-one-edit-v1")
        #expect(stored.ingredients[2].tier == "reference")
        let input = ManualProductAnalysisInput(product: stored, listStatus: .partial, catalogVersion: 1)
        #expect(input.ingredients[1].ingredientID == "glycerin")
        #expect(input.ingredients.map(\.originalText) == texts)
        #expect(input.listStatus == .partial)
        let snapshot = try JSONDecoder().decode(RoutineProductSnapshot.self,
            from: JSONEncoder().encode(RoutineProductSnapshot(stored)))
        let normalizer = try IngredientNormalizer(catalog: .loadBundled())
        let routine = PersonalAnalysisInput.make(steps: [snapshot.step], period: .am, normalizer: normalizer)
        #expect(routine.products[0].ingredients == stored.ingredients)
        #expect(routine.products[0].ingredients[1].ingredientID == "glycerin")
        #expect(routine.products[0].ingredients[2].ingredientID == "4-isobutylresorcinol")
        #expect(routine.products[0].listStatus == .partial)
    }

    @Test func barcodeTextCanReachReviewForClassification() {
        var draft = ManualProductDraft()
        draft.name = "Label"
        draft.rawIngredientList = "water, 123456789012"
        #expect(draft.validationErrors().isEmpty)
        draft.rawIngredientList = "water, 1234"
        #expect(!draft.validationErrors().isEmpty)
    }

    @Test func excludedOnlyCoverageIsUnknownAndMalformedResponsesAreRejected() throws {
        let json = """
        {"contractVersion":1,"status":"ok","coverage":"unknown","ingredients":[
          {"index":0,"originalText":"Made in USA.","mapping":"unmatched","excluded":true,"exclusionReason":"country-of-manufacture"}]}
        """
        let decoder = JSONDecoder()
        let response = try decoder.decode(IngredientResolveResponse.self, from: Data(json.utf8))
        #expect(try response.validatedIngredients(for: ["Made in USA."]).identityCoverage == "unknown")
        for invalid in [json.replacingOccurrences(of: "\"unknown\"", with: "\"complete\""),
                        json.replacingOccurrences(of: "\"index\":0", with: "\"index\":1"),
                        json.replacingOccurrences(of: "\"unmatched\"", with: "\"confirmed\",\"ingredientID\":\"water\""),
                        json.replacingOccurrences(of: "\"unmatched\"", with: "\"unmatched\",\"ingredientID\":\"Bad ID\"")] {
            let bad = try decoder.decode(IngredientResolveResponse.self, from: Data(invalid.utf8))
            #expect(throws: BackendAnalysisAPIError.self) { try bad.validatedIngredients(for: ["Made in USA."]) }
        }
        #expect(throws: BackendAnalysisAPIError.self) { try response.validatedIngredients(for: ["different text"]) }
    }
}

struct IngredientFallbackHandoffTests {
    private func fixture() throws -> (RoutineStepItem, AnalysisRequestPayload, AnalysisResponsePayload, IngredientNormalizer) {
        let product = DemoProduct(id: "label-fixture", name: "Label", brand: "Fixture", category: .serum,
            subtype: "test", ingredients: ["Water", "niacinamdie", "Questions or comments?"], ingredientListStatus: .partial)
        let step = RoutineProductSnapshot(product).step
        let catalog = IngredientAliasCatalog(version: 1, ingredients: [
            CanonicalIngredient(id: "water", name: "Water", aliases: [], classes: [])], ambiguousTerms: [])
        let normalizer = IngredientNormalizer(catalog: catalog)
        let request = PersonalAnalysisInput.make(steps: [step], period: .am, normalizer: normalizer)
        let json = """
        {"contractVersion":1,"ruleVersion":"ai-analysis-v1","period":"am","activeCatalogVersion":1,
         "outcome":"unknown","completeness":"incomplete","productIDs":["\(step.id.uuidString)"],"limitations":[],
         "findings":[{"ruleID":"coverage.unresolved-input","ruleStatus":"system-coverage","outcome":"unknown",
           "categoryID":"coverage-gap","productIDs":["\(step.id.uuidString)"],"ingredientIDs":[],
           "explanation":"The full label is not attested.","reason":"partial-list","limitations":[]}],
         "ingredientVerification":{"contractVersion":1,"activeCatalogVersion":1,"resolverVersion":"catalog-text-support-v2",
          "providerStatus":"ok","products":[{"productID":"\(step.id.uuidString)","listStatus":"partial","coverage":"complete","status":"ok",
           "ingredients":[
            {"index":0,"originalText":"Water","mapping":"confirmed","ingredientID":"water","canonicalName":"Water"},
            {"index":1,"originalText":"niacinamdie","mapping":"confirmed","ingredientID":"niacinamide","canonicalName":"Niacinamide",
             "resolutionMethod":"ai-supported-correction","resolverVersion":"catalog-text-support-v2","resolutionCatalogVersion":"fixture-v1",
             "correction":{"originalText":"niacinamdie","canonicalName":"Niacinamide","policy":"catalog-text-support-v2"}},
            {"index":2,"originalText":"Questions or comments?","mapping":"unmatched","excluded":true,"exclusionReason":"contact-text"}]}]}}
        """
        return (step, request, try JSONDecoder().decode(AnalysisResponsePayload.self, from: Data(json.utf8)), normalizer)
    }

    @Test func verifiedFeedbackRefreshesAndReopensCatalogSnapshotsWithoutLocalDowngrade() throws {
        let (step, request, response, normalizer) = try fixture()
        try AccountDataAPI.validate(response, for: request, catalogVersion: 1)
        #expect(response.ingredientVerification != nil)
        let refreshed = try PersonalAnalysisInput.refreshingVerifiedSteps([step], request: request, response: response)
        let reopened = try JSONDecoder().decode([RoutineStepItem].self, from: JSONEncoder().encode(refreshed))
        let next = PersonalAnalysisInput.make(steps: reopened, period: .am, normalizer: normalizer)
        #expect(next.products[0].ingredients[1].ingredientID == "niacinamide")
        #expect(next.products[0].ingredients[1].originalText == "niacinamdie")
        #expect(next.products[0].ingredients[1].resolutionMethod == "ai-supported-correction")
        #expect(next.products[0].ingredients[1].resolverVersion == "catalog-text-support-v2")
        #expect(next.products[0].ingredients[2].isExcluded)
        #expect(next.products[0].listStatus == .partial)
        #expect(reopened[0].id == step.id && reopened[0].product?.reference == step.product?.reference)
        let saved = try JSONDecoder().decode(AnalysisResponsePayload.self, from: JSONEncoder().encode(response))
        #expect(saved.ingredientVerification?.products[0].ingredients[1].ingredientID == "niacinamide")
    }

    @Test func malformedFeedbackCannotRefreshSnapshotOrChangeListAttestation() throws {
        let (step, request, response, _) = try fixture()
        let data = try JSONEncoder().encode(response)
        let json = try #require(String(data: data, encoding: .utf8))
        for invalid in [json.replacingOccurrences(of: "niacinamdie", with: "different text"),
                        json.replacingOccurrences(of: "\"index\":1", with: "\"index\":0"),
                        json.replacingOccurrences(of: "\"coverage\":\"complete\"", with: "\"coverage\":\"unknown\""),
                        json.replacingOccurrences(of: "\"listStatus\":\"partial\"", with: "\"listStatus\":\"complete\""),
                        json.replacingOccurrences(of: "\"ingredientID\":\"niacinamide\"", with: "\"ingredientID\":\"Bad ID\"")] {
            let bad = try JSONDecoder().decode(AnalysisResponsePayload.self, from: Data(invalid.utf8))
            do {
                try AccountDataAPI.validate(bad, for: request, catalogVersion: 1)
                _ = try PersonalAnalysisInput.refreshingVerifiedSteps([step], request: request, response: bad)
                Issue.record("Malformed feedback was accepted")
            } catch { }
        }
    }

    @Test func newerServerCatalogRequiresCoherentVerifiedFeedback() throws {
        let (_, request, response, _) = try fixture()
        // An older phone can accept identities independently verified by a newer server.
        try AccountDataAPI.validate(response, for: request, catalogVersion: 0)
        var legacy = response
        legacy.ingredientVerification = nil
        #expect(throws: APIClientError.self) { try AccountDataAPI.validate(legacy, for: request, catalogVersion: 0) }
        var inconsistent = response
        let data = try JSONEncoder().encode(try #require(response.ingredientVerification))
        let text = try #require(String(data: data, encoding: .utf8))
        inconsistent.ingredientVerification = try JSONDecoder().decode(IngredientVerificationPayload.self,
            from: Data(text.replacingOccurrences(of: "\"activeCatalogVersion\":1", with: "\"activeCatalogVersion\":999").utf8))
        #expect(throws: APIClientError.self) { try AccountDataAPI.validate(inconsistent, for: request, catalogVersion: 1) }
    }

    @Test @MainActor func degradedSaveKeepsVerifiedIdentitiesAndPersistsRetryableRows() async throws {
        let texts = ["Water", "damaged botanical"]
        let product = ManualProduct(name: "Partial", rawIngredientList: texts.joined(separator: ", "),
                                    ingredients: texts.map { .init(originalText: $0, status: .unmatched, warning: nil) })
        let json = """
        {"contractVersion":1,"status":"degraded","failureCode":"provider_rate_limited","providerStatus":"provider_rate_limited",
         "coverage":"partial","persisted":{"productPath":"productIngredients/\(product.id.uuidString)"},"ingredients":[
          {"index":0,"originalText":"Water","mapping":"confirmed","ingredientID":"water","canonicalName":"Water"},
          {"index":1,"originalText":"damaged botanical","mapping":"unmatched","reason":"ai-unavailable"}]}
        """
        let response = try JSONDecoder().decode(IngredientResolveResponse.self, from: Data(json.utf8))
        var stored: ManualProduct?
        let outcome = await ManualProductSaving.save(product, coverage: "unknown", persist: { response }, writeLocal: {
            stored = try JSONDecoder().decode(ManualProduct.self, from: JSONEncoder().encode($0))
        })
        #expect(outcome.error == nil && outcome.coverage == "partial")
        #expect(stored?.ingredients[0].ingredientID == "water")
        #expect(stored?.ingredients[1].needsReview == true)
        #expect(stored?.listAttestedComplete == false)
        #expect(outcome.note?.contains("could not be verified") == true)
    }

    @Test func explicitReviewHoldSurvivesSerializationAndAnalysisInput() throws {
        var ingredient = NormalizedIngredient(originalText: "Vitamin C", status: .unmatched, warning: nil)
        ingredient.reviewRequired = true
        let reopened = try JSONDecoder().decode(NormalizedIngredient.self, from: JSONEncoder().encode(ingredient))
        let product = ManualProduct(name: "Hold", rawIngredientList: "Vitamin C", ingredients: [reopened])
        let input = ManualProductAnalysisInput(product: product, listStatus: .partial, catalogVersion: 1)
        #expect(reopened.needsReview)
        #expect(input.ingredients[0].reviewRequired == true)
    }
}

struct EvidenceCoveragePresentationTests {
    @Test func groupsCoverageWithoutGroupingSupportedWarnings() throws {
        let json = """
        {"contractVersion":1,"ruleVersion":"test","period":"pm","activeCatalogVersion":1,
         "outcome":"findings","completeness":"incomplete","productIDs":["p"],"limitations":[],
         "coverage":{"status":"incomplete","unknownIngredientCount":0,"missingReferenceCount":0,
          "limitations":[],"analysisKnowledgeGapCount":8,"limitedIngredients":[],
          "checks":{"skinProfile":{"status":"not_assessed","requested":true,"scope":"Verified profile claims only.",
            "assessedIngredientIDs":[],"unassessedIngredientIDs":["propylene-glycol"]}}},
         "findings":[
          {"ruleID":"coverage.reference-evidence-insufficient","ruleStatus":"system-coverage","outcome":"unknown",
           "categoryID":"coverage-gap","productIDs":["p"],"ingredientIDs":[],"explanation":"Limited interaction evidence.","reason":"gap","limitations":[]},
          {"ruleID":"research.skin-fit","ruleStatus":"ai-assisted","outcome":"caution","severity":"low",
           "categoryID":"ai-research","productIDs":["p"],"ingredientIDs":["propylene-glycol"],
           "explanation":"Source-supported warning.","reason":"claim","limitations":[]}]}
        """
        let response = try JSONDecoder().decode(AnalysisResponsePayload.self, from: Data(json.utf8))
        // No identified count in this payload, so the card does not claim every identity was confirmed.
        #expect(response.coverage?.identitySummary == "No unidentified ingredients were reported.")
        #expect(response.findings.filter { $0.isCoverageOnly }.count == 1)
        #expect(response.findings.filter { $0.isSupported && !$0.isCoverageOnly }.count == 1)
        #expect(response.coverage?.checks?["skinProfile"]?.statusLabel == "Not checked")
        #expect(response.knowledgeSummary == nil)  // an empty list is not a count of 8
        let reopened = try JSONDecoder().decode(AnalysisResponsePayload.self, from: JSONEncoder().encode(response))
        #expect(reopened.coverage?.checks?["skinProfile"]?.status == "not_assessed")
    }

    @Test func unidentifiedAndLegacyCoverageRemainReadable() throws {
        let json = """
        {"status":"incomplete","unknownIngredientCount":1,"missingReferenceCount":0,"limitations":[],
         "unidentifiedRows":[{"productID":"p","index":0,"originalText":"Mystery Complex 9"}]}
        """
        let coverage = try JSONDecoder().decode(AnalysisCoveragePayload.self, from: Data(json.utf8))
        #expect(coverage.identitySummary == "1 ingredient could not be identified.")
        #expect(coverage.unidentifiedRows?.first?.originalText == "Mystery Complex 9")
        #expect(coverage.checks == nil)
    }
}

struct KnowledgeLimitationPresentationTests {
    private func decode(_ json: String) throws -> AnalysisResponsePayload {
        try JSONDecoder().decode(AnalysisResponsePayload.self, from: Data(json.utf8))
    }

    private func knowledgeFinding(_ id: String, _ product: String, _ text: String) -> String {
        """
        {"ruleID":"coverage.analysis-knowledge-limited","ruleStatus":"system-coverage","outcome":"unknown",
         "categoryID":"coverage-gap","productIDs":["\(product)"],"ingredientIDs":["\(id)"],"originalText":"\(text)",
         "explanation":"Ingredient identity is verified in the reference catalog; approved analysis knowledge is limited.",
         "reason":"reference-identity-limited-knowledge","limitations":[],"evidence":[]}
        """
    }

    @Test func groupsDistinctIngredientsAndKeepsEveryProduct() throws {
        let json = """
        {"contractVersion":1,"ruleVersion":"t","period":"pm","activeCatalogVersion":1,"outcome":"findings",
         "completeness":"incomplete","productIDs":["a","b","c"],"limitations":[],
         "coverage":{"status":"incomplete","unknownIngredientCount":0,"missingReferenceCount":0,"limitations":[],
          "identifiedIngredientCount":5,"assessmentLevel":"limited","analysisKnowledgeGapCount":2,
          "limitedIngredients":[
           {"ingredientID":"propylene-glycol","canonicalName":"PROPYLENE GLYCOL","productIDs":["a","b","c"],
            "checks":["interactions"],"reason":"no-knowledge-record"},
           {"ingredientID":"stearyl-alcohol","canonicalName":"STEARYL ALCOHOL","productIDs":["b"],
            "checks":["interactions","skinProfile"],"reason":"provider-unavailable"}]},
         "findings":[
          {"ruleID":"coverage.analysis-knowledge-limited","ruleStatus":"system-coverage","outcome":"unknown",
           "categoryID":"coverage-gap","productIDs":["a","b","c"],"ingredientIDs":["propylene-glycol","stearyl-alcohol"],
           "explanation":"x","reason":"y","reasonCode":"analysis-knowledge-limited","limitations":[]},
          {"ruleID":"retinoid-exfoliant","ruleStatus":"ai-assisted","outcome":"caution","severity":"moderate",
           "categoryID":"ingredient-combination","productIDs":["a","b"],"ingredientIDs":["retinol","glycolic-acid"],
           "explanation":"Supported warning.","reason":"r","limitations":[]}]}
        """
        let response = try decode(json)
        let limited = response.knowledgeLimitations
        #expect(limited.map(\.id) == ["propylene-glycol", "stearyl-alcohol"])
        #expect(limited[0].productIDs == ["a", "b", "c"])
        #expect(limited[1].checksText == "Interactions, Skin profile guidance")
        #expect(response.knowledgeSummary == "Analysis information is limited for 2 ingredients.")
        #expect(response.coverage?.identitySummary == "All ingredient identities were confirmed.")
        #expect(response.checkStatusLabel == "Checked with limitations")
        // The supported warning stays a prominent card; it is never folded into the coverage summary.
        #expect(WhatToChange.allCards(from: response.findings).count == 1)
        #expect(response.otherCoverageGaps.isEmpty)
        #expect(WhatToChange.verdict(for: response) == "1 thing to keep an eye on")
        // Messages match the missing item: retry for the provider, never spelling or the full label.
        let hints = response.missingInformationHints()
        #expect(hints == ["Some information couldn’t be retrieved this time. Try the analysis again later."])
        #expect(limited[0].nextStep.hasPrefix("Nothing to fix"))
    }

    @Test func olderSavedAnalysisWithOneCardPerRowCollapsesAndIsNotCalledUnknown() throws {
        let rows = [("propylene-glycol", "a", "PROPYLENE GLYCOL"), ("propylene-glycol", "b", "PROPYLENE GLYCOL"),
                    ("sodium-lauryl-sulfate", "a", "SODIUM LAURYL SULFATE"), ("stearyl-alcohol", "c", "STEARYL ALCOHOL"),
                    ("propylene-glycol", "c", "PROPYLENE GLYCOL")]
        let json = """
        {"contractVersion":1,"ruleVersion":"t","period":"pm","activeCatalogVersion":1,"outcome":"unknown",
         "completeness":"incomplete","productIDs":["a","b","c"],"limitations":[],
         "coverage":{"status":"incomplete","unknownIngredientCount":0,"missingReferenceCount":0,"limitations":[],
          "analysisKnowledgeGapCount":5},
         "findings":[\(rows.map { knowledgeFinding($0.0, $0.1, $0.2) }.joined(separator: ","))]}
        """
        let response = try decode(json)
        let limited = response.knowledgeLimitations
        #expect(limited.count == 3)
        #expect(limited.first { $0.id == "propylene-glycol" }?.productIDs == ["a", "b", "c"])
        #expect(response.knowledgeSummary == "Analysis information is limited for 3 ingredients.")
        #expect(response.findings.allSatisfy { $0.outcomeTitle == "Limited analysis information" })
        #expect(response.findings.allSatisfy { $0.isCoverageOnly })
        #expect(response.assessmentLevel == "limited")  // derived; the payload has no assessmentLevel
        #expect(WhatToChange.verdict(for: response) == AnalysisResponsePayload.limitedTitle)
        #expect(response.missingInformationHints().isEmpty)  // no spelling or label advice for verified identities
    }

    @Test func realIdentityGapKeepsStrongerWordingAndItsOwnHint() throws {
        let json = """
        {"contractVersion":1,"ruleVersion":"t","period":"pm","activeCatalogVersion":1,"outcome":"unknown",
         "completeness":"incomplete","productIDs":["a"],"limitations":[],
         "coverage":{"status":"incomplete","unknownIngredientCount":1,"missingReferenceCount":0,"limitations":[]},
         "findings":[\(knowledgeFinding("propylene-glycol", "a", "PROPYLENE GLYCOL")),
          {"ruleID":"coverage.unresolved-input","ruleStatus":"system-coverage","outcome":"unknown","categoryID":"coverage-gap",
           "productIDs":["a"],"ingredientIDs":[],"originalText":"Mystery Complex 9","explanation":"x",
           "reason":"normalization-unknown","limitations":[]}]}
        """
        let response = try decode(json)
        #expect(response.assessmentLevel == "minimal")
        #expect(WhatToChange.verdict(for: response) == AnalysisResponsePayload.incompleteTitle)
        #expect(response.otherCoverageGaps.count == 1)
        #expect(response.otherCoverageGaps.first?.coverageTitle == "Ingredient not identified")
        let hints = response.missingInformationHints()
        #expect(hints.count == 1)
        #expect(hints[0].contains("\u{201C}Mystery Complex 9\u{201D}"))
        #expect(!hints[0].contains("PROPYLENE GLYCOL"))
    }

    @Test func missingNewFieldsNeverImplyFullCoverage() throws {
        let json = """
        {"contractVersion":1,"ruleVersion":"t","period":"am","activeCatalogVersion":1,"outcome":"unknown",
         "completeness":"incomplete","productIDs":["a"],"findings":[],"limitations":[]}
        """
        let response = try decode(json)
        #expect(response.assessmentLevel != "full")
        #expect(response.knowledgeLimitations.isEmpty)
        #expect(response.checkStatusLabel == "Incomplete check")
        let roundTrip = try decode(String(decoding: try JSONEncoder().encode(response), as: UTF8.self))
        #expect(roundTrip.coverage == nil)
    }
}
