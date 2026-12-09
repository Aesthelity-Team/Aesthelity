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

@MainActor
struct RoutineConfidenceTests {
    /// Generated from the wire contract, including duplicate occurrences and per-check ID scopes.
    static func saved(listStatuses: [String] = ["complete", "complete"],
                      rowIDs: [[String?]] = [["water", "niacinamide"], ["glycerin", "panthenol"]],
                      knowledgeGaps: Set<String> = [], assisted: Bool = false,
                      interactionsFailed: Bool = false, missingContext: Bool = false) throws -> SavedPersonalAnalysis {
        let productIDs = listStatuses.indices.map { _ in UUID().uuidString }
        var requestProducts: [[String: Any]] = []
        var verifiedProducts: [[String: Any]] = []
        var allIDs = Set<String>()
        var unknown = 0
        for i in listStatuses.indices {
            let values = listStatuses[i] == "unavailable" ? [] : rowIDs[i]
            let requestRows: [[String: Any]] = values.enumerated().map { index, id in
                var row: [String: Any] = ["originalText": id ?? "Unrecognized label \(index)", "mapping": id == nil ? "unmatched" : "confirmed"]
                if let id { row["ingredientID"] = id; allIDs.insert(id) } else { unknown += 1 }
                return row
            }
            let verificationRows = requestRows.enumerated().map { index, value in
                var row = value
                row["index"] = index
                row["resolutionMethod"] = assisted ? "ai-supported-correction" : "name"
                row["source"] = assisted ? "ai" : "approved"
                return row
            }
            requestProducts.append(["productID": productIDs[i], "listStatus": listStatuses[i], "ingredients": requestRows, "catalogVersion": 1])
            let count = values.compactMap { $0 }.count
            verifiedProducts.append(["productID": productIDs[i], "listStatus": listStatuses[i], "status": "ok",
                "coverage": count == 0 ? "unknown" : count == values.count ? "complete" : "partial", "ingredients": verificationRows])
        }
        let expected = allIDs.count >= 2 || unknown > 0
        let gaps = interactionsFailed ? allIDs : knowledgeGaps
        let assessed = expected ? allIDs.subtracting(gaps).sorted() : []
        func check(_ status: String, requested: Bool = true, assessed: [String] = [], unassessed: [String] = []) -> [String: Any] {
            ["status": status, "requested": requested, "scope": "Fixture scope", "assessedIngredientIDs": assessed, "unassessedIngredientIDs": unassessed]
        }
        let checks = ["identity": check(allIDs.isEmpty ? "not_assessed" : unknown == 0 ? "assessed" : "partial", assessed: allIDs.sorted()),
                      "interactions": check(!expected ? "not_applicable" : interactionsFailed ? "unavailable" : gaps.isEmpty && unknown == 0 ? "assessed" : "partial",
                                            requested: expected, assessed: assessed, unassessed: expected ? gaps.sorted() : []),
                      "skinProfile": check("not_applicable", requested: false),
                      "recordedAllergens": check(missingContext ? "not_assessed" : "not_applicable")]
        let incomplete = listStatuses.contains { $0 != "complete" } || unknown > 0 || !gaps.isEmpty || missingContext
        let requestJSON: [String: Any] = ["contractVersion": 1, "period": "am", "products": requestProducts,
            "recordedAllergies": ["status": missingContext ? "unknown" : "known", "ingredientIDs": []]]
        let responseJSON: [String: Any] = ["contractVersion": 1, "ruleVersion": "fixture", "period": "am", "activeCatalogVersion": 1,
            "outcome": "noFindings", "completeness": incomplete ? "incomplete" : "complete", "productIDs": productIDs, "findings": [], "limitations": [],
            "coverage": ["status": incomplete ? "incomplete" : "complete", "unknownIngredientCount": unknown, "identifiedIngredientCount": allIDs.count,
                "analysisKnowledgeGapCount": expected ? gaps.count : 0, "missingReferenceCount": 0, "limitations": [], "checks": checks,
                "assessmentLevel": interactionsFailed ? "minimal" : incomplete ? "limited" : "full"],
            "ingredientVerification": ["contractVersion": 1, "activeCatalogVersion": 1, "resolverVersion": "fixture-v1", "providerStatus": "ok", "products": verifiedProducts]]
        let decoder = JSONDecoder()
        return SavedPersonalAnalysis(schemaVersion: 1, routineID: UUID(),
            request: try decoder.decode(AnalysisRequestPayload.self, from: JSONSerialization.data(withJSONObject: requestJSON)),
            response: try decoder.decode(AnalysisResponsePayload.self, from: JSONSerialization.data(withJSONObject: responseJSON)),
            productNames: Dictionary(uniqueKeysWithValues: productIDs.enumerated().map { ($0.element, "Product \($0.offset + 1)") }), savedAt: Date())
    }

    @Test func countsSeparateOccurrencesUniqueKnowledgeAndAIProvenance() throws {
        let value = try Self.saved(rowIDs: [["water", "niacinamide"], ["water", "glycerin"]], knowledgeGaps: ["water"], assisted: true)
        let evidence = try #require(RoutineConfidence.Evidence(value))
        #expect(evidence.breakdown.assisted == 4)
        #expect(evidence.breakdown.reliable == 0)
        #expect(evidence.breakdown.unresolved == 0)
        #expect(evidence.breakdown.identifiedUnique == 3)
        #expect(evidence.breakdown.limitedUnique == 1)
        #expect(evidence.breakdown.supportedUnique == 2)
    }

    @Test func unavailableProductIsCountedSeparatelyFromManyKnownRows() throws {
        let value = try Self.saved(listStatuses: ["complete", "unavailable"], rowIDs: [["water", "niacinamide", "glycerin", "panthenol"], []])
        let evidence = try #require(RoutineConfidence.Evidence(value))
        #expect(evidence.breakdown.unavailableLists == 1)
        #expect(evidence.breakdown.reliable == 4)
    }

    @Test func legacyMetadataIsUnavailableRatherThanZero() throws {
        var value = try Self.saved()
        var response = value.response
        response.coverage = nil
        value = SavedPersonalAnalysis(schemaVersion: 1, routineID: value.routineID, request: value.request,
            response: response, productNames: value.productNames, savedAt: value.savedAt)
        #expect(RoutineConfidence.Evidence(value) == nil)
        #expect(RoutineConfidence.evaluate(value) == nil)
    }

    @Test func snapshotFreshnessIgnoresCompletionTicks() {
        let id = UUID()
        let first = RoutineStepItem(id: id, stepNumber: 1, title: "Cleanser", subtitle: "", state: .incomplete)
        let completed = RoutineStepItem(id: id, stepNumber: 1, title: "Cleanser", subtitle: "Done", state: .complete)
        #expect(PersonalAnalysisInput.confidenceKey([first]) == PersonalAnalysisInput.confidenceKey([completed]))
        let changed = RoutineStepItem(id: id, stepNumber: 1, title: "Different product", subtitle: "", state: .incomplete)
        #expect(PersonalAnalysisInput.confidenceKey([first]) != PersonalAnalysisInput.confidenceKey([changed]))
    }
    @Test func availableInformationRatingTable() throws {
        #expect(try RoutineConfidence.evaluate(Self.saved())?.rating == .high)
        #expect(try RoutineConfidence.evaluate(Self.saved(listStatuses: ["partial", "complete"]))?.rating == .moderate)
        #expect(try RoutineConfidence.evaluate(Self.saved(listStatuses: ["complete", "unavailable"]))?.rating == .moderate)
        #expect(try RoutineConfidence.evaluate(Self.saved(rowIDs: [[nil], [nil]]))?.rating == .limited)
        #expect(try RoutineConfidence.evaluate(Self.saved(assisted: true))?.rating == .moderate)
        #expect(try RoutineConfidence.evaluate(Self.saved(interactionsFailed: true))?.rating == .limited)
    }

    @Test func identifiedMajorityReceivesCreditDespiteUnresolvedRows() throws {
        let quarter = try Self.saved(rowIDs: [["water", nil], ["glycerin", "panthenol"]])
        let above = try Self.saved(rowIDs: [["water", nil], ["glycerin", "panthenol", nil]])
        #expect(RoutineConfidence.evaluate(quarter)?.rating == .moderate)
        #expect(RoutineConfidence.evaluate(above)?.rating == .moderate)
    }

    @Test func completedKnowledgeChecksReceiveCredit() throws {
        let quarter = try Self.saved(knowledgeGaps: ["water"])
        let above = try Self.saved(rowIDs: [["water", "niacinamide"], ["glycerin", "panthenol", "retinol"]], knowledgeGaps: ["water", "retinol"])
        let bounded = try #require(RoutineConfidence.evaluate(quarter))
        #expect(bounded.rating == .high)
        #expect(bounded.breakdown.unresolved == 0)
        #expect(bounded.reasons.contains { $0.code == .limitedKnowledge })
        #expect(!bounded.reasons.contains { $0.code == .unresolvedIdentification })
        #expect(RoutineConfidence.evaluate(above)?.rating == .moderate)
    }

    @Test func zeroDenominatorsAndMissingContextAreFeatureSpecific() throws {
        let empty = try Self.saved(listStatuses: ["unavailable"], rowIDs: [[]])
        #expect(RoutineConfidence.evaluate(empty)?.rating == .limited)
        let single = try Self.saved(listStatuses: ["complete"], rowIDs: [["water"]], missingContext: true)
        let value = try #require(RoutineConfidence.evaluate(single))
        #expect(value.rating == .high)
        #expect(value.breakdown.supportedUnique == 0)
        #expect(value.breakdown.notAssessedUnique == 1)
        #expect(value.contextLimitations.count >= 2)
        #expect(try RoutineConfidence.evaluate(Self.saved(missingContext: true))?.rating == .high)
    }

    @Test func oneSupportedFindingCannotRescueUnassessableRoutine() throws {
        let original = try Self.saved(interactionsFailed: true)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(original.response)) as? [String: Any])
        json["outcome"] = "findings"
        json["findings"] = [["ruleID": "fixture-supported", "categoryID": "interaction", "outcome": "caution", "ruleStatus": "supported",
            "productIDs": original.request.products.map(\.productID), "ingredientIDs": [],
            "explanation": "One supported finding", "reason": "Fixture", "limitations": []]]
        let response = try JSONDecoder().decode(AnalysisResponsePayload.self, from: JSONSerialization.data(withJSONObject: json))
        let saved = SavedPersonalAnalysis(schemaVersion: 1, routineID: original.routineID, request: original.request,
            response: response, productNames: original.productNames, savedAt: original.savedAt)
        #expect(RoutineConfidence.evaluate(saved)?.rating == .limited)
        #expect(saved.response.findings.count == 1)
    }

    @Test func occurrenceAndUniqueCountsStayAccurateUnderPositivePolicy() throws {
        let first: [String?] = (0..<50).map { $0 < 13 ? nil : "water" }
        let second: [String?] = (0..<50).map { $0 < 13 ? nil : "glycerin" }
        let unresolved = try Self.saved(rowIDs: [first, second])
        #expect(RoutineConfidence.evaluate(unresolved)?.breakdown.unresolved == 26)
        #expect(RoutineConfidence.evaluate(unresolved)?.rating == .moderate)
        let ids = (0..<100).map { "ingredient-\($0)" }
        let uniqueRows: [[String?]] = [Array(ids.prefix(50)), Array(ids.suffix(50))]
        let exactly = try Self.saved(rowIDs: uniqueRows, knowledgeGaps: Set(ids.prefix(25)))
        let above = try Self.saved(rowIDs: uniqueRows, knowledgeGaps: Set(ids.prefix(26)))
        #expect(RoutineConfidence.evaluate(exactly)?.rating == .high)
        #expect(RoutineConfidence.evaluate(above)?.rating == .high)
    }

    @Test func oneUnidentifiedProductCannotHideBehindOtherProductOccurrences() throws {
        let many: [String?] = (0..<99).map { $0.isMultiple(of: 2) ? "water" : "glycerin" }
        let saved = try Self.saved(rowIDs: [many, [nil]])
        #expect(RoutineConfidence.evaluate(saved)?.rating == .moderate)
    }

    @Test func excludedPackagingCannotMakeAnEmptyProductLookWellSupported() throws {
        let original = try Self.saved(rowIDs: [["water", "niacinamide"], [nil]])
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(original.response)) as? [String: Any])
        var verification = try #require(json["ingredientVerification"] as? [String: Any])
        var products = try #require(verification["products"] as? [[String: Any]])
        var rows = try #require(products[1]["ingredients"] as? [[String: Any]])
        rows[0]["excluded"] = true
        rows[0]["exclusionReason"] = "Packaging text"
        products[1]["ingredients"] = rows
        verification["products"] = products
        json["ingredientVerification"] = verification
        var coverage = try #require(json["coverage"] as? [String: Any])
        coverage["unknownIngredientCount"] = 0
        coverage["status"] = "complete"
        coverage["assessmentLevel"] = "full"
        var checks = try #require(coverage["checks"] as? [String: [String: Any]])
        checks["identity"]?["status"] = "assessed"
        checks["interactions"]?["status"] = "assessed"
        coverage["checks"] = checks
        json["coverage"] = coverage
        json["completeness"] = "complete"
        let response = try JSONDecoder().decode(AnalysisResponsePayload.self, from: JSONSerialization.data(withJSONObject: json))
        let saved = SavedPersonalAnalysis(schemaVersion: 1, routineID: original.routineID, request: original.request,
            response: response, productNames: original.productNames, savedAt: original.savedAt)
        let result = try #require(RoutineConfidence.evaluate(saved))
        #expect(result.rating == .moderate)
        #expect(result.breakdown.excluded == 1)
        #expect(result.breakdown.unresolved == 0)
        #expect(result.reasons.contains { $0.code == .unusableProduct })
    }

    @Test func broadIdentityCoverageWithLargeKnowledgeGapsRemainsUseful() throws {
        let ids = (0..<20).map { "ingredient-\($0)" }
        let rows: [[String?]] = [Array(ids.prefix(10)), Array(ids.suffix(10))]
        let value = try #require(RoutineConfidence.evaluate(Self.saved(rowIDs: rows, knowledgeGaps: Set(ids.prefix(18)))))
        #expect(value.rating == .moderate)
        #expect(value.breakdown.limitedUnique == 18)
        #expect(value.reasons.contains { $0.code == .limitedKnowledge })
        #expect(value.summary.contains("completed 2 of 20"))
        #expect(value.ruleVersion == 2)
    }

    @Test func mostlyUnidentifiedInputStillHasLowConfidence() throws {
        let value = try #require(RoutineConfidence.evaluate(Self.saved(rowIDs: [["water", nil, nil, nil], ["glycerin", nil, nil, nil]])))
        #expect(value.rating == .low)
        #expect(value.breakdown.unresolved == 6)
    }

    @Test func highRequiresBroadCheckSupportAndDoesNotHideMissingLists() throws {
        let ids = (0..<8).map { "ingredient-\($0)" }
        let rows: [[String?]] = [Array(ids.prefix(4)), Array(ids.suffix(4))]
        #expect(try RoutineConfidence.evaluate(Self.saved(rowIDs: rows, knowledgeGaps: Set(ids.prefix(3))))?.rating == .high)
        #expect(try RoutineConfidence.evaluate(Self.saved(rowIDs: rows, knowledgeGaps: Set(ids.prefix(4))))?.rating == .moderate)
        #expect(try RoutineConfidence.evaluate(Self.saved(listStatuses: ["complete", "unavailable"]))?.rating == .moderate)
    }

    @Test func sharedFreshnessAndNotAnalyzedState() throws {
        let value = try Self.saved()
        #expect(RoutineConfidence.state(saved: nil, routineID: value.routineID, request: value.request,
            names: value.productNames, catalogVersion: 1, steps: []) == .notAnalyzed)
        let shared = RoutineConfidence.state(saved: value, routineID: value.routineID, request: value.request,
            names: value.productNames, catalogVersion: 1, steps: [])
        #expect(shared == .rated(try #require(RoutineConfidence.evaluate(value))))
        var changed = value.request
        changed.researchContext = ResearchContext(productNames: value.productNames, skin: .init(skinType: "Dry", concerns: []), allergenNames: [])
        #expect(RoutineConfidence.state(saved: value, routineID: value.routineID, request: changed,
            names: value.productNames, catalogVersion: 1, steps: []) == .needsUpdating)
        var snapshotBound = value
        snapshotBound.confidenceInputKey = Data([1, 2, 3])
        #expect(RoutineConfidence.state(saved: snapshotBound, routineID: value.routineID, request: value.request,
            names: value.productNames, catalogVersion: 1, steps: []) == .needsUpdating)
    }

}


import XCTest
import SwiftUI

@MainActor
final class RoutineConfidenceLayoutTests: XCTestCase {
    func testExpandedBreakdownAtLargestDynamicType() throws {
        let saved = try RoutineConfidenceTests.saved(listStatuses: ["partial", "complete"], knowledgeGaps: ["water"])
        let confidence = try XCTUnwrap(RoutineConfidence.evaluate(saved))
        let normal = UIHostingController(rootView: RoutineConfidenceBreakdown(confidence: confidence, initiallyExpanded: true))
        let large = UIHostingController(rootView: RoutineConfidenceBreakdown(confidence: confidence, initiallyExpanded: true)
            .environment(\.dynamicTypeSize, .accessibility5))
        let width: CGFloat = 390
        let normalSize = normal.sizeThatFits(in: CGSize(width: width, height: 20000))
        let largeSize = large.sizeThatFits(in: CGSize(width: width, height: 20000))
        XCTAssertGreaterThan(largeSize.height, normalSize.height)
        XCTAssertLessThan(largeSize.height, 20000)
        let renderer = ImageRenderer(content: RoutineConfidenceBreakdown(confidence: confidence, initiallyExpanded: true)
            .environment(\.dynamicTypeSize, .accessibility5)
            .frame(width: width).fixedSize(horizontal: false, vertical: true))
        var rendered: UIImage?
        renderer.render(rasterizationScale: 1) { size, draw in
            rendered = UIGraphicsImageRenderer(size: size).image { context in
                context.cgContext.translateBy(x: 0, y: size.height)
                context.cgContext.scaleBy(x: 1, y: -1)
                draw(context.cgContext)
            }
        }
        let image = try XCTUnwrap(rendered)
        let pixels = try XCTUnwrap(image.cgImage?.dataProvider?.data) as Data
        XCTAssertGreaterThan(Set(pixels).count, 8, "The rendered breakdown must contain visible content.")
        let attachment = XCTAttachment(image: image)
        attachment.name = "Expanded confidence breakdown - largest Dynamic Type"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
