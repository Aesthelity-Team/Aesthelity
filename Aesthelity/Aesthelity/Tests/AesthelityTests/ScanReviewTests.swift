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

    // MARK: - Wrapped ingredient names

    @Test func aNameWrappedOntoTwoLinesStaysOneIngredient() {
        let scan = output(section: "Water, Glycerin, Sodium\nHyaluronate, Niacinamide,\nPanthenol")

        #expect(scan.parsedIngredientCandidates == ["Water", "Glycerin", "Sodium Hyaluronate", "Niacinamide", "Panthenol"])
    }

    @Test func aWrappedNameStaysOneIngredientWhenItComesFromAWholeScan() {
        let label = "Ingredients: Water, Sodium\nHyaluronate, Glycerin,\nCetearyl Alcohol"
        let scan = LabelScanOutput(
            rawText: label,
            recognizedLines: label.components(separatedBy: "\n"),
            averageConfidence: 0.9,
            source: .photoLibrary
        )

        #expect(scan.parsedIngredientCandidates == ["Water", "Sodium Hyaluronate", "Glycerin", "Cetearyl Alcohol"])
        #expect(ManualProductDraft.fromScan(scan)?.rawIngredientList == "Water\nSodium Hyaluronate\nGlycerin\nCetearyl Alcohol")
    }

    @Test func aHyphenatedNameBrokenAcrossLinesKeepsItsHyphen() {
        let scan = output(section: "Water, Polyglyceryl-\n3 Beeswax, Glycerin")

        #expect(scan.parsedIngredientCandidates == ["Water", "Polyglyceryl-3 Beeswax", "Glycerin"])
    }

    @Test func aListWithOneIngredientPerLineIsNotJoined() {
        let scan = output(section: "Water\nGlycerin\nSodium Hyaluronate\nNiacinamide")

        #expect(scan.parsedIngredientCandidates == ["Water", "Glycerin", "Sodium Hyaluronate", "Niacinamide"])
    }

    @Test func aCommaInsideANameDoesNotMakeALineBreakCountAsAWrap() {
        let scan = output(section: "1,3-Butylene Glycol\nWater\nGlycerin")

        #expect(scan.parsedIngredientCandidates == ["1,3-Butylene Glycol", "Water", "Glycerin"])
    }

    @Test func sectionHeadingsStillStartANewLineAfterAWrappedName() {
        let scan = output(section: "Active Ingredients: Zinc Oxide 15%\nInactive Ingredients: Water, Sodium\nHyaluronate, Glycerin")

        #expect(scan.parsedIngredientCandidates == ["Zinc Oxide", "Water", "Sodium Hyaluronate", "Glycerin"])
    }

    @Test func eachSectionDecidesForItselfWhetherItsLineBreaksAreWraps() {
        let scan = output(section: "Active Ingredients: Zinc Oxide 10%\nTitanium Dioxide 5%\nInactive Ingredients: Water, Glycerin, Dimethicone")

        #expect(scan.parsedIngredientCandidates == ["Zinc Oxide", "Titanium Dioxide", "Water", "Glycerin", "Dimethicone"])
    }

    @Test func separateActivesAndAWrappedInactiveNameAreBothHandledOnOneLabel() {
        let label = "Active Ingredients: Zinc Oxide 10%\nTitanium Dioxide 5%\nInactive Ingredients: Water, Sodium\nHyaluronate, Glycerin"
        let scan = LabelScanOutput(
            rawText: label,
            recognizedLines: label.components(separatedBy: "\n"),
            averageConfidence: 0.9,
            source: .photoLibrary
        )

        #expect(scan.parsedIngredientCandidates == ["Zinc Oxide", "Titanium Dioxide", "Water", "Sodium Hyaluronate", "Glycerin"])
    }

    // MARK: - Headings on their own lines (through the real extraction path)

    /// Builds a scan from raw label text only, so the ingredient section comes from the real extractor.
    private func scanned(_ label: String) -> LabelScanOutput {
        LabelScanOutput(
            rawText: label,
            recognizedLines: label.components(separatedBy: "\n"),
            averageConfidence: 0.9,
            source: .photoLibrary
        )
    }

    @Test func headingsOnTheirOwnLinesKeepEachSectionSeparate() {
        let scan = scanned("""
        Active Ingredients:
        Zinc Oxide 10%
        Titanium Dioxide 5%
        Inactive Ingredients:
        Water, Sodium
        Hyaluronate, Glycerin
        """)

        #expect(scan.parsedIngredientCandidates == ["Zinc Oxide", "Titanium Dioxide", "Water", "Sodium Hyaluronate", "Glycerin"])
    }

    @Test func headingsWithoutColonsKeepEachSectionSeparate() {
        let scan = scanned("""
        Active Ingredients
        Zinc Oxide 10%
        Titanium Dioxide 5%
        Inactive Ingredients
        Water, Sodium
        Hyaluronate, Glycerin
        """)

        #expect(scan.parsedIngredientCandidates == ["Zinc Oxide", "Titanium Dioxide", "Water", "Sodium Hyaluronate", "Glycerin"])
    }

    @Test func otherIngredientsAndMayContainHeadingsOnTheirOwnLinesStartNewSections() {
        let scan = scanned("""
        Active Ingredients:
        Zinc Oxide 10%
        Titanium Dioxide 5%
        Other Ingredients:
        Water, Sodium
        Hyaluronate
        May Contain:
        CI 77891
        """)

        #expect(scan.parsedIngredientCandidates == ["Zinc Oxide", "Titanium Dioxide", "Water", "Sodium Hyaluronate", "CI 77891"])
    }

    @Test func aLabelWithOnlyHeadingsStillHasNoIngredients() {
        let scan = scanned("""
        Active Ingredients:
        Inactive Ingredients:
        """)

        #expect(scan.parsedIngredientCandidates.isEmpty)
        #expect(!scan.hasIdentifiedIngredients)
    }

    @Test func aHeadingFollowedByOnlyDirectionsStillHasNoIngredients() {
        let scan = scanned("""
        Active Ingredients:
        Directions: Apply daily.
        """)

        #expect(!scan.hasIdentifiedIngredients)
    }

    // MARK: - Commas inside brackets and numbers are not list separators

    @Test func aCommaInsideParenthesesDoesNotJoinALineSeparatedList() {
        let scan = scanned("""
        Ingredients:
        Water
        Fragrance (Parfum, Linalool)
        Glycerin
        Niacinamide
        """)

        #expect(scan.parsedIngredientCandidates == ["Water", "Fragrance (Parfum, Linalool)", "Glycerin", "Niacinamide"])
    }

    @Test func aCommaInsideSquareBracketsDoesNotJoinALineSeparatedList() {
        let scan = scanned("""
        Ingredients:
        Water
        Blend [Alpha, Beta]
        Glycerin
        """)

        #expect(scan.parsedIngredientCandidates == ["Water", "Blend [Alpha, Beta]", "Glycerin"])
    }

    @Test func aNumericCommaInALineSeparatedListKeepsTheNameWholeAndNeighborsApart() {
        let scan = scanned("""
        Ingredients:
        Water
        1,3-Butylene Glycol
        Glycerin
        """)

        #expect(scan.parsedIngredientCandidates == ["Water", "1,3-Butylene Glycol", "Glycerin"])
    }

    @Test func aParentheticalCommaAndAWrappedNameWorkTogetherInACommaList() {
        let scan = scanned("""
        Ingredients:
        Water, Fragrance (Parfum, Linalool), Sodium
        Hyaluronate, Glycerin
        """)

        #expect(scan.parsedIngredientCandidates == ["Water", "Fragrance (Parfum, Linalool)", "Sodium Hyaluronate", "Glycerin"])
    }
}
