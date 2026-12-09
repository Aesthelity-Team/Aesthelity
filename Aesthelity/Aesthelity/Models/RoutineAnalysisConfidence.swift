import Foundation
import CryptoKit

/// Information quality, independent of findings and category-based layering.
struct RoutineAnalysisConfidence: Equatable {
    enum Rating: String, Codable { case high = "High", moderate = "Moderate", low = "Low", limited = "Limited" }
    enum Reason: String, Codable {
        case partialLists, unavailableLists, unusableProduct, assistedIdentification, unresolvedIdentification
        case limitedKnowledge, incompleteChecks, insufficientAssessment
    }
    struct Breakdown: Equatable {
        let products: Int
        let completeLists: Int
        let partialLists: Int
        let unavailableLists: Int
        /// Mutually exclusive occurrence counts; excluded packaging is reported separately.
        let reliable: Int
        let assisted: Int
        let unresolved: Int
        let excluded: Int
        /// Unique identified ingredients, independent of occurrence counts above.
        let identifiedUnique: Int
        let supportedUnique: Int
        let limitedUnique: Int
        let notAssessedUnique: Int
    }
    struct Detail: Equatable, Identifiable {
        let code: Reason
        let text: String
        var id: Reason { code }
    }
    let rating: Rating
    let summary: String
    let reasons: [Detail]
    let breakdown: Breakdown
    let ruleVersion: Int
    let contextLimitations: [String]
}

enum RoutineAnalysisActivity: Equatable { case analyzing, failed }

enum RoutineConfidenceState: Equatable {
    case notAnalyzed
    case needsUpdating
    case rated(RoutineAnalysisConfidence)
}

extension SavedPersonalAnalysis {
    /// Same freshness gate for Home and the existing analysis page. Never performs I/O.
    func matches(routineID: UUID, request: AnalysisRequestPayload, names: [String: String],
                 catalogVersion: Int, steps: [RoutineStepItem]) -> Bool {
        schemaVersion == 1 && self.routineID == routineID && self.request == request && productNames == names
            && (confidenceInputKey == nil || confidenceInputKey == PersonalAnalysisInput.confidenceKey(steps))
            && (try? AccountDataAPI.validate(response, for: request, catalogVersion: catalogVersion)) != nil
    }
}

extension PersonalAnalysisInput {
    /// Snapshot changes invalidate confidence even if their normalized request happens to be equal.
    /// Completion ticks are deliberately excluded: they do not change analysis inputs.
    static func confidenceKey(_ steps: [RoutineStepItem]) -> Data? {
        struct Input: Encodable {
            let id: UUID
            let title: String
            let productID: UUID?
            let snapshot: RoutineProductSnapshot?
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(steps.map { Input(id: $0.id, title: $0.title, productID: $0.productId, snapshot: $0.product) }) else { return nil }
        return Data(SHA256.hash(data: data))
    }
}

/// Pure, versioned application policy. No I/O, AI calls or persisted rating state.
enum RoutineConfidence {
    static func state(saved: SavedPersonalAnalysis?, routineID: UUID, request: AnalysisRequestPayload,
                      names: [String: String], catalogVersion: Int, steps: [RoutineStepItem]) -> RoutineConfidenceState {
        guard let saved else { return .notAnalyzed }
        guard saved.matches(routineID: routineID, request: request, names: names,
                            catalogVersion: catalogVersion, steps: steps) else { return .needsUpdating }
        guard let confidence = evaluate(saved) else { return .needsUpdating }
        return .rated(confidence)
    }

    static let ruleVersion = 2
    // Product policy, not a calibrated probability. Credit information we actually have:
    // lists 20 points, ingredient identity 40, completed applicable checks 40.
    // Unknown identities also reduce check credit; an assessed subset cannot stand in for the whole list.
    static let highInformationThreshold = 85.0
    static let moderateInformationThreshold = 50.0

    static func evaluate(_ saved: SavedPersonalAnalysis) -> RoutineAnalysisConfidence? {
        guard let evidence = Evidence(saved), let coverage = saved.response.coverage else { return nil }
        let counts = evidence.breakdown
        typealias Detail = RoutineAnalysisConfidence.Detail
        var reasons: [Detail] = []
        func products(_ status: IngredientListStatus) -> String {
            saved.request.products.filter { $0.listStatus == status }
                .map { saved.productNames[$0.productID] ?? "Product" }.joined(separator: ", ")
        }
        if counts.unavailableLists > 0 {
            reasons.append(.init(code: .unavailableLists,
                text: "Ingredient lists are unavailable for: \(products(.unavailable)). Add or scan their ingredient lists."))
        }
        if counts.partialLists > 0 {
            reasons.append(.init(code: .partialLists,
                text: "Ingredient lists are partial for: \(products(.partial)). Add or scan the full label when available."))
        }
        if counts.unresolved > 0 {
            let labels = saved.request.products.flatMap { product in
                (evidence.rows[product.productID] ?? []).filter { !$0.isExcluded && $0.ingredientID == nil }
                    .map { "\($0.originalText) (\(saved.productNames[product.productID] ?? "Product"))" }
            }
            let preview = labels.prefix(5).joined(separator: "; ") + (labels.count > 5 ? "; and \(labels.count - 5) more" : "")
            reasons.append(.init(code: .unresolvedIdentification,
                text: "\(counts.unresolved) ingredient occurrences are unresolved or ambiguous: \(preview). Review the original label text."))
        }
        if evidence.productWithoutIdentity {
            let affected = saved.request.products.filter { product in
                let rows = evidence.rows[product.productID] ?? []
                return !rows.isEmpty && !rows.contains { !$0.isExcluded && $0.ingredientID != nil }
            }.map { saved.productNames[$0.productID] ?? "Product" }.joined(separator: ", ")
            reasons.append(.init(code: .unusableProduct,
                text: "No usable ingredient identities were confirmed for: \(affected). Review or scan the ingredient list on the product label."))
        }
        if counts.assisted > 0 {
            reasons.append(.init(code: .assistedIdentification,
                text: "\(counts.assisted) identified ingredient occurrences used AI-assisted or inferred matches. Provider confidence alone does not establish a reliable identity."))
        }
        if !evidence.knowledgeGaps.isEmpty {
            let names = Dictionary((coverage.limitedIngredients ?? []).map { ($0.ingredientID, $0.canonicalName) }, uniquingKeysWith: { first, _ in first })
            let labels = evidence.knowledgeGaps.sorted().prefix(5).map { names[$0] ?? $0.replacingOccurrences(of: "-", with: " ") }.joined(separator: ", ")
            reasons.append(.init(code: .limitedKnowledge,
                text: "Supporting analysis information is limited for \(counts.limitedUnique) unique identified \(counts.limitedUnique == 1 ? "ingredient" : "ingredients"), including \(labels). This is a knowledge gap, not an identification failure."))
        }
        let featureContextRules: Set<String> = ["coverage.allergy-input-unknown", "coverage.allergy-id-absent"]
        let otherSystemGaps = saved.response.otherCoverageGaps.contains { !featureContextRules.contains($0.ruleID) }
        let unexpectedCheckGap = evidence.checks.filter { !["recordedAllergens", "skinProfile", "identity", "interactions"].contains($0.key) }
            .contains { $0.value.isGap }
        // An incomplete envelope explained only by missing feature context does not
        // lower the ingredient/interaction rating. Every other unexplained gap does.
        let explainedIncomplete = counts.partialLists > 0 || counts.unavailableLists > 0 || counts.unresolved > 0
            || counts.limitedUnique > 0 || evidence.expectedCheckWithoutAssessment
            || saved.request.recordedAllergies.status != "known" || evidence.checks["recordedAllergens"]?.isGap == true
        let expectedPartialCheck = evidence.checks.contains { ["interactions", "skinProfile"].contains($0.key) && $0.value.isGap }
        let incompleteChecks = evidence.expectedCheckWithoutAssessment || expectedPartialCheck || otherSystemGaps || unexpectedCheckGap
            || (saved.response.ingredientVerification?.providerStatus != "ok")
            || (saved.response.hasIncompleteAssessment && !explainedIncomplete)
            || coverage.missingReferenceCount > 0 || coverage.assessmentLevel == "minimal"
        if incompleteChecks {
            let failed = evidence.checks.filter { ["interactions", "skinProfile"].contains($0.key) && $0.value.requested && $0.value.isGap }
                .map { AnalysisCheckCoveragePayload.title($0.key) }.sorted().joined(separator: ", ")
            reasons.append(.init(code: .incompleteChecks,
                text: failed.isEmpty ? "Some expected analysis coverage is incomplete. Analyze again to update the check."
                    : "Expected checks have incomplete coverage: \(failed). Analyze again when supporting information is available."))
        }
        let occurrences = counts.reliable + counts.assisted + counts.unresolved
        let identifiedOccurrences = counts.reliable + counts.assisted
        let identityShare = Double(identifiedOccurrences) / Double(max(1, occurrences))
        let listShare = (Double(counts.completeLists) + Double(counts.partialLists) * 0.5)
            / Double(max(1, counts.products))
        let requestedChecks = ["interactions", "skinProfile"].compactMap { evidence.checks[$0] }.filter(\.requested)
        let completedChecks = requestedChecks.reduce(0) { total, check in
            total + (["assessed", "partial"].contains(check.status) ? Set(check.assessedIngredientIDs).count : 0)
        }
        let possibleChecks = requestedChecks.count * counts.identifiedUnique
        let checkShare = Double(completedChecks) / Double(max(1, possibleChecks))
        let availablePoints = 20 * listShare + 40 * identityShare
            + (requestedChecks.isEmpty ? 0 : 40 * checkShare * identityShare)
        // A genuinely inapplicable check is omitted, rather than treated as missing information.
        let informationScore = availablePoints * 100 / (requestedChecks.isEmpty ? 60 : 100)
        let blocksHigh = counts.completeLists != counts.products || counts.unresolved > 0 || counts.assisted > 0
            || evidence.productWithoutIdentity || evidence.expectedCheckWithoutAssessment
            || otherSystemGaps || unexpectedCheckGap || coverage.missingReferenceCount > 0
            || coverage.assessmentLevel == "minimal" || saved.response.ingredientVerification?.providerStatus != "ok"
            || (saved.response.hasIncompleteAssessment && !explainedIncomplete)
        let rating: RoutineAnalysisConfidence.Rating
        if counts.identifiedUnique == 0 || !evidence.hasMeaningfulAssessment {
            rating = .limited
            reasons.insert(.init(code: .insufficientAssessment,
                text: "There is insufficient usable information for a meaningful overall assessment. Individual findings do not establish routine-wide coverage."), at: 0)
        } else if informationScore >= highInformationThreshold && !blocksHigh {
            rating = .high
        } else if informationScore >= moderateInformationThreshold {
            rating = .moderate
        } else {
            rating = .low
        }
        let identifiedText = "Identified \(identifiedOccurrences) of \(occurrences) ingredient entries"
        let checksText = possibleChecks > 0
            ? "completed \(completedChecks) of \(possibleChecks) applicable ingredient-level checks"
            : "no additional ingredient-level checks apply"
        let summary: String
        switch rating {
        case .high:
            summary = "Strong available information supports this check. \(identifiedText); \(checksText)."
        case .moderate:
            summary = "Useful information supports this check. \(identifiedText); \(checksText). Remaining gaps are listed in the breakdown."
        case .low:
            summary = "A small amount of usable information supports this check. \(identifiedText); \(checksText)."
        case .limited:
            summary = "There is too little usable information for a meaningful overall assessment."
        }
        return .init(rating: rating, summary: summary, reasons: reasons, breakdown: counts,
                     ruleVersion: ruleVersion, contextLimitations: evidence.contextLimitations)
    }
}

// Counts come only from validated, already returned metadata. Missing fields are not zero.
extension RoutineConfidence {
    struct Evidence {
        let breakdown: RoutineAnalysisConfidence.Breakdown
        let rows: [String: [NormalizedIngredient]]
        let checks: [String: AnalysisCheckCoveragePayload]
        let knowledgeScope: Set<String>
        let knowledgeGaps: Set<String>
        let productWithoutIdentity: Bool
        let hasMeaningfulAssessment: Bool
        let expectedCheckWithoutAssessment: Bool
        let contextLimitations: [String]

        init?(_ saved: SavedPersonalAnalysis) {
            let request = saved.request
            let response = saved.response
            guard saved.schemaVersion == 1, (try? AccountDataAPI.validate(response, for: request, catalogVersion: response.activeCatalogVersion)) != nil,
                  let verification = response.ingredientVerification,
                  let rows = try? verification.validatedRows(for: request, catalogVersion: response.activeCatalogVersion),
                  let coverage = response.coverage,
                  let checks = coverage.checks,
                  let reportedIdentified = coverage.identifiedIngredientCount,
                  let reportedKnowledgeGaps = coverage.analysisKnowledgeGapCount,
                  Set(["identity", "interactions", "skinProfile", "recordedAllergens"]).isSubset(of: Set(checks.keys)),
                  coverage.unknownIngredientCount >= 0, coverage.missingReferenceCount >= 0, reportedIdentified >= 0, reportedKnowledgeGaps >= 0,
                  (coverage.assessmentLevel == nil || ["full", "limited", "minimal"].contains(coverage.assessmentLevel ?? "")) else { return nil }
            let allRows = request.products.flatMap { rows[$0.productID] ?? [] }
            let ingredients = allRows.filter { !$0.isExcluded }
            let identified = ingredients.filter { $0.ingredientID != nil }
            let ids = Set(identified.compactMap(\.ingredientID))
            let unresolved = ingredients.count - identified.count
            let identityStatus = ids.isEmpty ? "not_assessed" : unresolved > 0 ? "partial" : "assessed"
            guard reportedIdentified == ids.count, coverage.unknownIngredientCount == unresolved,
                  checks["identity"]?.requested == true, checks["identity"]?.status == identityStatus,
                  Set(checks["identity"]?.assessedIngredientIDs ?? []) == ids else { return nil }
            let skin = request.researchContext?.skin
            let expectsSkin = skin?.skinType != nil || !(skin?.concerns.isEmpty ?? true)
            let expectsInteractions = ids.count >= 2 || unresolved > 0
            guard checks["skinProfile"]?.requested == expectsSkin,
                  checks["interactions"]?.requested == expectsInteractions else { return nil }
            for check in checks.values {
                let assessed = Set(check.assessedIngredientIDs)
                let unassessed = Set(check.unassessedIngredientIDs)
                guard ["assessed", "partial", "not_assessed", "unavailable", "not_applicable"].contains(check.status),
                      assessed.isSubset(of: ids), unassessed.isSubset(of: ids),
                      assessed.isDisjoint(with: unassessed) else { return nil }
            }
            var scope = Set<String>()
            var gaps = Set<String>()
            var meaningful = false
            var emptyExpected = false
            for key in ["interactions", "skinProfile"] {
                guard let check = checks[key] else { return nil }
                if !check.requested {
                    guard check.status == "not_applicable" else { return nil }
                    continue
                }
                guard check.status != "not_applicable" else { return nil }
                let assessed = Set(check.assessedIngredientIDs)
                let unassessed = Set(check.unassessedIngredientIDs)
                guard assessed.union(unassessed) == ids,
                      check.status != "assessed" || unassessed.isEmpty else { return nil }
                scope.formUnion(assessed.union(unassessed))
                gaps.formUnion(unassessed)
                if ["assessed", "partial"].contains(check.status), !assessed.isEmpty { meaningful = true }
                if assessed.isEmpty || ["unavailable", "not_assessed"].contains(check.status) { emptyExpected = true }
            }
            guard reportedKnowledgeGaps == gaps.count else { return nil }
            if let limited = coverage.limitedIngredients {
                guard Set(limited.map(\.ingredientID)) == gaps else { return nil }
            }
            // AI provenance is never converted into an independently reliable identity merely
            // because the provider called it confirmed. Unknown methods remain inferred.
            let reliableMethods: Set<String> = ["name", "alias", "catalog", "cas-number", "name-without-parenthetical", "alias-without-parenthetical", "equivalent-label-aliases", "equivalent-label-aliases-without-parenthetical"]
            let reliable = identified.filter { row in
                guard let method = row.resolutionMethod,
                      reliableMethods.contains(method),
                      !(row.source ?? "").lowercased().contains("ai"),
                      row.correction == nil, !row.reviewRequired else { return false }
                return true
            }.count
            var context: [String] = []
            if !expectsSkin { context.append("No skin profile was supplied. Personalized skin guidance is not assessed; ingredient and interaction checks do not require it.") }
            if request.recordedAllergies.status != "known" { context.append("Ingredient allergens were not recorded. The recorded-allergen check is unavailable; this does not change ingredient identification or interaction coverage.") }
            if request.recordedAllergies.status == "known", checks["recordedAllergens"]?.isGap == true {
                context.append("The recorded-allergen check has incomplete information. Its personalized conclusions remain limited independently of ingredient and interaction coverage.")
            }
            if !expectsInteractions { context.append("An interaction check is not applicable to the identified ingredients in this routine.") }
            self.breakdown = .init(products: request.products.count,
                completeLists: request.products.filter { $0.listStatus == .complete }.count,
                partialLists: request.products.filter { $0.listStatus == .partial }.count,
                unavailableLists: request.products.filter { $0.listStatus == .unavailable }.count,
                reliable: reliable, assisted: identified.count - reliable, unresolved: unresolved,
                excluded: allRows.count - ingredients.count, identifiedUnique: ids.count,
                supportedUnique: scope.subtracting(gaps).count, limitedUnique: gaps.count,
                notAssessedUnique: ids.subtracting(scope).count)
            self.rows = rows
            self.checks = checks
            self.knowledgeScope = scope
            self.knowledgeGaps = gaps
            self.productWithoutIdentity = request.products.contains { product in
                let included = (rows[product.productID] ?? []).filter { !$0.isExcluded }
                return !(rows[product.productID] ?? []).isEmpty && !included.contains { $0.ingredientID != nil }
            }
            // With no expected knowledge-dependent check (e.g. one known ingredient,
            // no skin context), missing context alone must never force Limited.
            self.hasMeaningfulAssessment = meaningful || (!expectsInteractions && !expectsSkin && !ids.isEmpty)
            self.expectedCheckWithoutAssessment = emptyExpected
            self.contextLimitations = context
        }
    }
}
