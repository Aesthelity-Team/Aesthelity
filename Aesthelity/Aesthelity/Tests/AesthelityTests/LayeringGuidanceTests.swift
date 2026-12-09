import Foundation
import Testing
@testable import Aesthelity

struct LayeringGuidanceTests {
    private func step(_ name: String, _ category: DemoProductCategory,
                      status: IngredientListStatus = .complete) -> RoutineStepItem {
        RoutineProductSnapshot(DemoProduct(id: name, name: name, brand: "Fixture", category: category,
                                          subtype: "fixture", ingredients: ["Water"],
                                          ingredientListStatus: status)).step
    }

    @Test func suggestsCategoryOrderAndPreservesStepIdentity() {
        let inputs = [step("SPF", .sunscreen), step("Cream", .moisturizer),
                      step("Serum", .serum), step("Wash", .cleanser)]
        let result = LayeringGuidance.evaluate(inputs, period: .am)
        #expect(!result.isIncomplete)
        #expect(result.steps.map(\.name) == ["Wash", "Serum", "Cream", "SPF"])
        #expect(result.steps.map(\.id) == inputs.reversed().map(\.id))
        #expect(result.steps.first?.explanation == "Cleansing comes before leave-on products.")
        #expect(result.steps.allSatisfy { !$0.explanation.contains("Order unknown") })
        #expect(inputs.first?.title == "SPF")
    }

    @Test func mixedRoutineKeepsSavedOrderAndExplainsKnownRelationships() {
        let inputs = [step("SPF", .sunscreen), step("Wash", .cleanser)]
        let result = LayeringGuidance.evaluate(inputs, period: .pm)
        #expect(result.isIncomplete)
        #expect(result.steps.map(\.id) == inputs.map(\.id))
        #expect(result.steps.map(\.name) == ["SPF", "Wash"])
        #expect(result.steps.first?.explanation == "More product-type or usage information is needed to suggest a position.")
        #expect(result.steps.last?.explanation == "Cleansing comes before leave-on products.")
    }

    @Test(arguments: ["cleanser_gel", "obf-legacy-live"])
    func legacyCatalogProvenanceRecognizesBundledFictionalIDs(_ id: String) throws {
        let product = DemoProduct(id: id, name: "Saved product", brand: "Fixture",
                                  category: .cleanser, subtype: "gel", ingredients: ["Water"])
        var body = try #require(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(RoutineProductSnapshot(product))
        ) as? [String: Any])
        body.removeValue(forKey: "category")
        body.removeValue(forKey: "isFictional")
        let data = try JSONSerialization.data(withJSONObject: body)
        let legacy = try JSONDecoder().decode(RoutineProductSnapshot.self, from: data)
        #expect(legacy.isFictional == nil)
        #expect(legacy.provenance == (id == "cleanser_gel" ? "Fictional demo catalog" : "Catalog product"))
        #expect(LayeringGuidance.evaluate([legacy.step], period: .am).isIncomplete)
    }

    @Test func explicitLiveMetadataTakesPriorityOverLegacyFictionalLookup() {
        let product = DemoProduct(id: "cleanser_gel", name: "Live product", brand: "Fixture",
                                  category: .cleanser, subtype: "gel", ingredients: ["Water"],
                                  isFictional: false)
        #expect(RoutineProductSnapshot(product).provenance == "Catalog product")
    }

    @Test func multipleTreatmentsRetainRelativeOrderWithCaution() {
        let inputs = [step("Retinol", .treatment), step("Exfoliant", .treatment), step("Wash", .cleanser)]
        let result = LayeringGuidance.evaluate(inputs, period: .pm)
        #expect(result.steps.map(\.name) == ["Wash", "Retinol", "Exfoliant"])
        #expect(result.cautions.contains { $0.contains("does not assess their combined use") })
    }

    @Test(arguments: [IngredientListStatus.partial, .unavailable])
    func incompleteListsStillSupportCategoryGuidance(_ status: IngredientListStatus) {
        let inputs = [step("Cream", .moisturizer), step("Wash", .cleanser, status: status)]
        let result = LayeringGuidance.evaluate(inputs, period: .am)
        #expect(!result.isIncomplete)
        #expect(result.steps.map(\.name) == ["Wash", "Cream"])
        #expect(result.steps.first?.explanation == "Cleansing comes before leave-on products.")
        #expect(inputs.last?.product?.listStatus == status.rawValue)
    }

    @Test func knownCategoryWithoutIngredientNamesStillSupportsOrdering() {
        let cleanser = DemoProduct(id: "no-list", name: "Wash", brand: "Fixture", category: .cleanser,
                                   subtype: "fixture", ingredients: [], ingredientListStatus: .unavailable)
        let inputs = [step("Cream", .moisturizer), RoutineProductSnapshot(cleanser).step]
        let result = LayeringGuidance.evaluate(inputs, period: .am)
        #expect(!result.isIncomplete)
        #expect(result.steps.map(\.name) == ["Wash", "Cream"])
        #expect(inputs.last?.product?.ingredientNames.isEmpty == true)
    }

    @Test(arguments: [DemoProductCategory.toner, .mist, .mask])
    func unsupportedCategoriesStayUncertain(_ category: DemoProductCategory) {
        #expect(LayeringGuidance.evaluate([step("Other", category)], period: .am).isIncomplete)
        let inputs = [step("Cream", .moisturizer), step("Other", category), step("Wash", .cleanser, status: .partial)]
        let result = LayeringGuidance.evaluate(inputs, period: .am)
        #expect(result.steps.map(\.id) == inputs.map(\.id))
        #expect(result.steps.last?.explanation == "Cleansing comes before leave-on products.")
        #expect(result.steps[1].explanation == "More product-type or usage information is needed to suggest a position.")
    }

    @Test func missingSnapshotAndEmptyRoutineStayUncertain() {
        let legacy = RoutineStepItem(stepNumber: 1, title: "Cleanser", subtitle: "", state: .incomplete)
        #expect(LayeringGuidance.evaluate([legacy], period: .am).isIncomplete)
        #expect(LayeringGuidance.evaluate([], period: .am).isIncomplete)
        #expect(LayeringGuidance.evaluate([step("SPF", .sunscreen)], period: .pm).isIncomplete)
    }

    @Test func legacySnapshotsDecodeWithoutCategory() throws {
        let product = try #require(step("Wash", .cleanser).product)
        var body = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(product)) as? [String: Any])
        body.removeValue(forKey: "category")
        let legacy = try JSONDecoder().decode(RoutineProductSnapshot.self, from: JSONSerialization.data(withJSONObject: body))
        #expect(legacy.category == nil)
        #expect(LayeringGuidance.evaluate([legacy.step], period: .am).isIncomplete)
    }

    @Test func manualProductCoverageRemainsUnverified() throws {
        let normalizer = try IngredientNormalizer(catalog: .loadBundled())
        let draft = ManualProductDraft(name: "Manual", rawIngredientList: "Water")
        guard case .completed(let manual) = draft.submit(using: normalizer) else {
            Issue.record("Expected a valid manual product")
            return
        }
        #expect(LayeringGuidance.evaluate([RoutineProductSnapshot(manual).step], period: .am).isIncomplete)
    }
}
