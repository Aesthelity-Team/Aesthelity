//
//  ScanReviewTests.swift
//  AesthelityTests
//
//  Hands a scanned label's ingredients to the review screen (#42).
//

import Foundation
import Testing
@testable import Aesthelity

struct ScanReviewTests {
    private func output(section: String?, rawText: String = "Brand\nIngredients: Water") -> LabelScanOutput {
        LabelScanOutput(
            rawText: rawText,
            recognizedLines: rawText.components(separatedBy: "\n"),
            ingredientSectionText: section,
            averageConfidence: 0.9,
            source: .photoLibrary
        )
    }

    @Test func scannedIngredientsFillTheReviewFormOnePerLineWithoutAProductName() throws {
        let scan = output(section: "Water, Glycerin, Niacinamide")
        let draft = try #require(ManualProductDraft.fromScan(scan))

        #expect(draft.rawIngredientList == "Water\nGlycerin\nNiacinamide")
        #expect(draft.name.isEmpty)
        #expect(draft.brand.isEmpty)
    }

    @Test func theReviewListKeepsEveryScannedNameInOrder() throws {
        let scan = output(section: "Water, Glycerin, Fragrance (Parfum, Linalool), 1,3-Butylene Glycol, Niacinamide")
        let draft = try #require(ManualProductDraft.fromScan(scan))
        let reviewed = IngredientLabelParser.entriesForValidation(in: draft.rawIngredientList).compactMap(\.name)

        #expect(scan.parsedIngredientCandidates.count == 5)
        #expect(reviewed == scan.parsedIngredientCandidates)
    }

    @Test func aScanWithNoIngredientsHasNothingToReview() {
        #expect(ManualProductDraft.fromScan(output(section: nil)) == nil)
        #expect(ManualProductDraft.fromScan(output(section: "")) == nil)
        #expect(ManualProductDraft.fromScan(output(section: "Ingredients:")) == nil)
    }

    @Test func theProductMustBeNamedBeforeItsScannedIngredientsAreReviewed() throws {
        var draft = try #require(ManualProductDraft.fromScan(output(section: "Water, Glycerin")))

        let errors = draft.validationErrors()
        #expect(errors.count == 1)
        #expect(errors.first?.field == .name)

        draft.name = "Hydrating Serum"
        #expect(draft.validationErrors().isEmpty)
    }

    @Test func aScannedListIsNotCalledCompleteUntilThePersonSaysSo() throws {
        let draft = try #require(ManualProductDraft.fromScan(output(section: "Water, Glycerin")))
        #expect(!draft.listAttestedComplete)
        // The manual form starts with the box ticked; a scan must not.
        #expect(ManualProductDraft().listAttestedComplete)
    }
}
