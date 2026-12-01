//
//  AnalysisCoverageTests.swift
//  AesthelityTests
//
//  Unit tests for analysis coverage states, detection of missing/unmatched data,
//  and fail-closed safety handling.
//

import Testing
import Foundation
@testable import Aesthelity

struct AnalysisCoverageTests {

    // MARK: - Scenario 1: Complete Coverage

    @Test func completeInputReportsCompleteCoverage() throws {
        let json = """
        {
            "contractVersion": 1,
            "ruleVersion": "1.0.0",
            "period": "am",
            "activeCatalogVersion": 1,
            "outcome": "noFindings",
            "completeness": "complete",
            "productIDs": ["cleanser_gel", "serum_vitamin_c"],
            "findings": [],
            "coverage": {
                "status": "complete",
                "unknownIngredientCount": 0,
                "missingReferenceCount": 0,
                "limitations": ["Only currently approved reference records were considered."]
            },
            "summary": "Full analysis completed with all ingredient data verified.",
            "limitations": ["Informational only. This is not a diagnosis or a safety guarantee."],
            "displayLabel": "No findings"
        }
        """

        let data = try #require(json.data(using: .utf8))
        let payload = try JSONDecoder().decode(AnalysisResponsePayload.self, from: data)

        #expect(payload.contractVersion == 1)
        #expect(payload.completeness == .known(.complete))
        #expect(payload.hasCompleteCoverage == true)
        #expect(payload.isLimitedCoverage == false)
        #expect(payload.coverage != nil)
        #expect(payload.coverage?.status == .known(.complete))
        #expect(payload.coverage?.unknownIngredientCount == 0)
        #expect(payload.coverage?.missingReferenceCount == 0)
        #expect(payload.findings.isEmpty)
        #expect(payload.summary == "Full analysis completed with all ingredient data verified.")
    }

    // MARK: - No saved rule applies

    @Test func noApplicableRulesShowsANeutralCardNotTheGreenOne() throws {
        let json = """
        {
            "contractVersion": 1,
            "ruleVersion": "ai-analysis-v1",
            "period": "am",
            "activeCatalogVersion": 1,
            "outcome": "noFindings",
            "completeness": "complete",
            "productIDs": ["cleanser_gel"],
            "findings": [],
            "coverage": {
                "status": "complete",
                "unknownIngredientCount": 0,
                "missingReferenceCount": 0,
                "limitations": [],
                "noApplicableRules": true
            },
            "limitations": ["Informational only. This is not a diagnosis or a safety guarantee."]
        }
        """

        let data = try #require(json.data(using: .utf8))
        let payload = try JSONDecoder().decode(AnalysisResponsePayload.self, from: data)

        #expect(payload.showsNoFindings)
        #expect(payload.noRulesApply)
        #expect(payload.displayLabel == nil)
        #expect(payload.clearTitle == AnalysisResponsePayload.noRulesTitle)
        #expect(payload.clearTitle != AnalysisResponsePayload.noFindingsTitle)
        #expect(payload.clearExplanation.contains("not a safety guarantee"))
    }

    @Test func theAllergyCheckNamesEachRecordedAllergyThatWasNotFound() {
        let clean = AllergyCheckPayload(recordedCount: 1, matchCount: 0, notFoundIDs: ["linalool"], allIngredientsIdentified: true)
        #expect(clean.notFoundLines.count == 1)
        #expect(clean.notFoundLines.first?.lowercased().contains("linalool") == true)
        #expect(clean.notFoundLines.first?.hasSuffix("was not found in the ingredients list.") == true)
        #expect(clean.noteLine == nil)

        let partial = AllergyCheckPayload(recordedCount: 1, matchCount: 0, notFoundIDs: ["linalool"], allIngredientsIdentified: false)
        #expect(partial.notFoundLines.first?.contains("the ingredients we could identify") == true)
        #expect(partial.noteLine?.contains("could not be identified") == true)

        let hit = AllergyCheckPayload(recordedCount: 2, matchCount: 1, notFoundIDs: ["limonene"], allIngredientsIdentified: true)
        #expect(hit.notFoundLines.count == 1)
        #expect(hit.noteLine == "1 recorded allergy was flagged above.")

        let none = AllergyCheckPayload(recordedCount: 0, matchCount: 0, allIngredientsIdentified: true)
        #expect(none.notFoundLines.isEmpty)
        #expect(none.noteLine == nil)
    }

    @Test func theProgressBarFillsAndNeverReachesTheEnd() {
        let start = AnalysisProgressBar.fraction(elapsed: 0, expectedSeconds: 45)
        let middle = AnalysisProgressBar.fraction(elapsed: 20, expectedSeconds: 45)
        let late = AnalysisProgressBar.fraction(elapsed: 300, expectedSeconds: 45)
        #expect(start == 0)
        #expect(middle > start)
        #expect(late > middle)
        #expect(late < 1)
    }

    @Test func aCleanResultWhereRulesRanKeepsTheGreenWording() throws {
        let json = """
        {
            "contractVersion": 1,
            "ruleVersion": "ai-analysis-v1",
            "period": "am",
            "activeCatalogVersion": 1,
            "outcome": "noFindings",
            "completeness": "complete",
            "productIDs": ["cleanser_gel"],
            "findings": [],
            "coverage": {
                "status": "complete",
                "unknownIngredientCount": 0,
                "missingReferenceCount": 0,
                "limitations": []
            },
            "limitations": [],
            "displayLabel": "No recorded conflicts"
        }
        """

        let data = try #require(json.data(using: .utf8))
        let payload = try JSONDecoder().decode(AnalysisResponsePayload.self, from: data)

        #expect(payload.showsNoFindings)
        #expect(!payload.noRulesApply)
        #expect(payload.clearTitle == AnalysisResponsePayload.noFindingsTitle)
    }

    // MARK: - Scenario 2: Partial & Incomplete Ingredient Information

    @Test func theCoverageCardNamesWhatIsMissingAndWhatToDo() throws {
        func gap(_ reason: String, products: [String], text: String? = nil) -> String {
            let original = text.map { "\"\($0)\"" } ?? "null"
            let ids = products.map { "\"\($0)\"" }.joined(separator: ",")
            return """
            {"ruleID": "coverage.test", "ruleStatus": "system-coverage", "outcome": "unknown",
             "categoryID": "coverage-gap", "severity": null, "productIDs": [\(ids)], "ingredientIDs": [],
             "matchedClassIDs": null, "explanation": "x", "reason": "\(reason)", "limitations": [],
             "originalText": \(original), "rowIndex": null}
            """
        }
        let findings = [
            gap("allergy-status-unknown", products: ["a", "b"]),
            gap("partial-list", products: ["b"]),
            gap("normalization-unknown", products: ["a"], text: "Mystery extract")
        ].joined(separator: ",")
        let json = """
        {"contractVersion": 1, "ruleVersion": "1.0.0", "period": "pm", "activeCatalogVersion": 1,
         "outcome": "unknown", "completeness": "incomplete", "productIDs": ["a", "b"],
         "findings": [\(findings)],
         "coverage": {"status": "incomplete", "unknownIngredientCount": 1, "missingReferenceCount": 0, "limitations": []},
         "summary": "s", "limitations": []}
        """
        let payload = try JSONDecoder().decode(AnalysisResponsePayload.self, from: try #require(json.data(using: .utf8)))
        let hints = payload.missingInformationHints(productNames: ["a": "Toner", "b": "Serum"])

        #expect(hints.count == 3)
        #expect(hints[0].contains("allergy question in your skin profile"))
        #expect(hints[1] == "Add the complete ingredient list for Serum.")
        #expect(hints[2].contains("\u{201C}Mystery extract\u{201D}"))
    }

    @Test func aCompleteResultHasNoMissingInformationHints() throws {
        let json = """
        {"contractVersion": 1, "ruleVersion": "1.0.0", "period": "am", "activeCatalogVersion": 1,
         "outcome": "noFindings", "completeness": "complete", "productIDs": ["a"], "findings": [],
         "coverage": {"status": "complete", "unknownIngredientCount": 0, "missingReferenceCount": 0, "limitations": []},
         "summary": "s", "limitations": []}
        """
        let payload = try JSONDecoder().decode(AnalysisResponsePayload.self, from: try #require(json.data(using: .utf8)))
        #expect(payload.missingInformationHints().isEmpty)
    }

    @Test func partialListReportsLimitedCoverageAndIdentifiesAffectedProduct() throws {
        let json = """
        {
            "contractVersion": 1,
            "ruleVersion": "1.0.0",
            "period": "pm",
            "activeCatalogVersion": 1,
            "outcome": "unknown",
            "completeness": "incomplete",
            "productIDs": ["mask_partial"],
            "findings": [
                {
                    "ruleID": "coverage.unresolved-input",
                    "ruleStatus": "system-coverage",
                    "outcome": "unknown",
                    "categoryID": "coverage-gap",
                    "severity": null,
                    "productIDs": ["mask_partial"],
                    "ingredientIDs": [],
                    "matchedClassIDs": null,
                    "explanation": "This product has a partial ingredient list.",
                    "reason": "partial-list",
                    "limitations": ["Unresolved input is not treated as safe or as a confirmed ingredient."],
                    "originalText": null,
                    "rowIndex": null
                }
            ],
            "coverage": {
                "status": "incomplete",
                "unknownIngredientCount": 0,
                "missingReferenceCount": 0,
                "limitations": ["One or more products have incomplete ingredient lists."]
            },
            "summary": "Analysis coverage is limited due to incomplete ingredient data.",
            "limitations": ["Informational only. This is not a diagnosis or a safety guarantee."]
        }
        """

        let data = try #require(json.data(using: .utf8))
        let payload = try JSONDecoder().decode(AnalysisResponsePayload.self, from: data)

        #expect(payload.hasCompleteCoverage == false)
        #expect(payload.isLimitedCoverage == true)
        #expect(payload.coverage?.status == .known(.incomplete))
        #expect(payload.findings.count == 1)

        let finding = try #require(payload.findings.first)
        #expect(finding.productIDs == ["mask_partial"])
        #expect(finding.reason == "partial-list")
        #expect(finding.outcome == .known(.unknown))
        #expect(finding.categoryID == "coverage-gap")
        #expect(finding.isUnknownOrCoverageGap == true)
    }

    @Test func unavailableListReportsLimitedCoverageAndIdentifiesAffectedProduct() throws {
        let json = """
        {
            "contractVersion": 1,
            "ruleVersion": "1.0.0",
            "period": "pm",
            "activeCatalogVersion": 1,
            "outcome": "unknown",
            "completeness": "incomplete",
            "productIDs": ["sunscreen_unknown"],
            "findings": [
                {
                    "ruleID": "coverage.unresolved-input",
                    "ruleStatus": "system-coverage",
                    "outcome": "unknown",
                    "categoryID": "coverage-gap",
                    "severity": null,
                    "productIDs": ["sunscreen_unknown"],
                    "ingredientIDs": [],
                    "matchedClassIDs": null,
                    "explanation": "This product's ingredient list is unavailable.",
                    "reason": "unavailable-list",
                    "limitations": ["Unresolved input is not treated as safe or as a confirmed ingredient."],
                    "originalText": null,
                    "rowIndex": null
                }
            ],
            "coverage": {
                "status": "incomplete",
                "unknownIngredientCount": 0,
                "missingReferenceCount": 0,
                "limitations": ["One or more products have unavailable ingredient lists."]
            },
            "summary": "Analysis coverage is limited.",
            "limitations": ["Informational only. This is not a diagnosis or a safety guarantee."]
        }
        """

        let data = try #require(json.data(using: .utf8))
        let payload = try JSONDecoder().decode(AnalysisResponsePayload.self, from: data)

        #expect(payload.hasCompleteCoverage == false)
        #expect(payload.isLimitedCoverage == true)
        #expect(payload.findings.count == 1)

        let finding = try #require(payload.findings.first)
        #expect(finding.productIDs == ["sunscreen_unknown"])
        #expect(finding.reason == "unavailable-list")
        #expect(finding.isUnknownOrCoverageGap == true)
    }

    // MARK: - Scenario 3: Unmatched / Unverified Ingredient Data

    @Test func unmatchedIngredientMarkedUnknownAndIdentifiesAffectedIngredient() throws {
        let json = """
        {
            "contractVersion": 1,
            "ruleVersion": "1.0.0",
            "period": "pm",
            "activeCatalogVersion": 1,
            "outcome": "unknown",
            "completeness": "incomplete",
            "productIDs": ["custom_moisturizer"],
            "findings": [
                {
                    "ruleID": "coverage.unresolved-input",
                    "ruleStatus": "system-coverage",
                    "outcome": "unknown",
                    "categoryID": "coverage-gap",
                    "severity": null,
                    "productIDs": ["custom_moisturizer"],
                    "ingredientIDs": [],
                    "matchedClassIDs": null,
                    "explanation": "This row could not be checked against an approved canonical ingredient record.",
                    "reason": "normalization-unknown",
                    "limitations": ["Unresolved input is not treated as safe or as a confirmed ingredient."],
                    "originalText": "Mystic Botanical Herb Extract",
                    "rowIndex": 3
                }
            ],
            "coverage": {
                "status": "incomplete",
                "unknownIngredientCount": 1,
                "missingReferenceCount": 0,
                "limitations": ["Unresolved ingredients cannot be checked against safety rules."]
            },
            "summary": "1 ingredient could not be verified against approved references.",
            "limitations": ["Informational only. This is not a diagnosis or a safety guarantee."]
        }
        """

        let data = try #require(json.data(using: .utf8))
        let payload = try JSONDecoder().decode(AnalysisResponsePayload.self, from: data)

        #expect(payload.hasCompleteCoverage == false)
        #expect(payload.coverage?.unknownIngredientCount == 1)

        let finding = try #require(payload.findings.first)
        #expect(finding.outcome == .known(.unknown))
        #expect(finding.categoryID == "coverage-gap")
        #expect(finding.isUnknownOrCoverageGap == true)
        #expect(finding.productIDs == ["custom_moisturizer"])
        #expect(finding.originalText == "Mystic Botanical Herb Extract")
        #expect(finding.rowIndex == 3)
        #expect(finding.reason == "normalization-unknown")

        // Crucial safety check: Unknown items must explicitly state they are not safe
        #expect(finding.limitations.contains { $0.contains("not treated as safe") })
    }

    // MARK: - Demo Scenarios & Legacy Fallback

    @Test func demoScenariosIncludeCompletePartialAndUnavailable() throws {
        let allScenarios = AnalysisDemoScenario.allCases
        #expect(allScenarios.contains(.noFindingAM))
        #expect(allScenarios.contains(.cautionPM))
        #expect(allScenarios.contains(.allergyMatch))
        #expect(allScenarios.contains(.partialProduct))
        #expect(allScenarios.contains(.unavailableProduct))

        let noFinding = AnalysisDemoScenario.noFindingAM
        #expect(noFinding.period == "am")
        #expect(noFinding.productIDs.contains("cleanser_gel"))

        let partial = AnalysisDemoScenario.partialProduct
        #expect(partial.productIDs == ["mask_partial"])
        #expect(partial.period == "pm")

        let unavailable = AnalysisDemoScenario.unavailableProduct
        #expect(unavailable.productIDs == ["sunscreen_unknown"])
        #expect(unavailable.period == "pm")
    }

    @Test func legacyPayloadWithoutCoverageObjectGracefullyFallsBack() throws {
        let json = """
        {
            "contractVersion": 1,
            "ruleVersion": "1.0.0",
            "period": "am",
            "activeCatalogVersion": 1,
            "outcome": "noFindings",
            "completeness": "complete",
            "productIDs": ["cleanser_gel"],
            "findings": [],
            "limitations": [],
            "displayLabel": "No findings"
        }
        """

        let data = try #require(json.data(using: .utf8))
        let payload = try JSONDecoder().decode(AnalysisResponsePayload.self, from: data)

        #expect(payload.coverage == nil)
        #expect(payload.hasCompleteCoverage == true)
        #expect(payload.isLimitedCoverage == false)
    }

    @Test func legacyIncompletePayloadWithoutCoverageFallsBackToLimited() throws {
        let json = """
        {
            "contractVersion": 1,
            "ruleVersion": "1.0.0",
            "period": "am",
            "activeCatalogVersion": 1,
            "outcome": "unknown",
            "completeness": "incomplete",
            "productIDs": ["mask_partial"],
            "findings": [],
            "limitations": []
        }
        """

        let data = try #require(json.data(using: .utf8))
        let payload = try JSONDecoder().decode(AnalysisResponsePayload.self, from: data)

        #expect(payload.coverage == nil)
        #expect(payload.hasCompleteCoverage == false)
        #expect(payload.isLimitedCoverage == true)
    }
}
