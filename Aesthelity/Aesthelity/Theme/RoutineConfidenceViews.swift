import SwiftUI

extension RoutineAnalysisConfidence.Rating {
    var tint: Color {
        switch self {
        case .high: Color(hex: "#22613B")
        case .moderate: Color(hex: "#805600")
        case .low: Color(hex: "#A34312")
        case .limited: Color(hex: "#595959")
        }
    }
}

/// Shared written rating and reason, with no fixed heights or truncation.
struct RoutineConfidenceLabel: View {
    let confidence: RoutineAnalysisConfidence
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(confidence.rating.rawValue) confidence")
                .font(.headline)
                .foregroundStyle(confidence.rating.tint)
            Text(confidence.summary)
                .font(.subheadline)
                .foregroundStyle(AppTheme.Semantic.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("analysis-confidence-rating")
    }
}

struct RoutineConfidenceBreakdown: View {
    let confidence: RoutineAnalysisConfidence
    @State private var expanded: Bool

    init(confidence: RoutineAnalysisConfidence, initiallyExpanded: Bool = false) {
        self.confidence = confidence
        _expanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Analysis confidence").font(.headline)
            RoutineConfidenceLabel(confidence: confidence)
            DisclosureGroup("Information behind this rating", isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 10) {
                    let counts = confidence.breakdown
                    Text("Product ingredient lists (\(counts.products) products): \(counts.completeLists) complete, \(counts.partialLists) partial, \(counts.unavailableLists) unavailable.")
                    Text("Ingredient occurrences (\(counts.reliable + counts.assisted + counts.unresolved), excluding packaging): \(counts.reliable) reliably identified, \(counts.assisted) AI-assisted or inferred identifications, \(counts.unresolved) unresolved or ambiguous. These categories do not overlap.")
                    if counts.excluded > 0 { Text("\(counts.excluded) packaging rows excluded from ingredient counts.") }
                    Text("Analysis knowledge (\(counts.identifiedUnique) unique identified ingredients): \(counts.supportedUnique) supported for applicable checks, \(counts.limitedUnique) with limited information, \(counts.notAssessedUnique) with no knowledge-dependent check applicable.")
                    ForEach(confidence.reasons) { reason in Text(reason.text) }
                    ForEach(confidence.contextLimitations, id: \.self) { Text($0) }
                    Text("Rating rules v\(confidence.ruleVersion)").font(.caption)
                }
                .font(.subheadline)
                .foregroundStyle(AppTheme.Semantic.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            }
            .font(.subheadline)
            .tint(AppTheme.Semantic.inkBrand)
            Text("Confidence reflects the information available for this check. It is not a safety rating.")
                .font(.footnote)
                .foregroundStyle(AppTheme.Semantic.inkSecondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.Semantic.surfaceRaised)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityIdentifier("analysis-confidence-breakdown")
    }
}

/// Reads only the existing device analysis. The link keeps the existing destination and actions.
struct RoutineConfidenceFooter: View {
    let routine: RoutineRecord?
    let steps: [RoutineStepItem]
    let period: RoutinePeriod
    let store: AnalysisStore
    let refresh: Bool
    let open: () -> Void
    var activity: RoutineAnalysisActivity? = nil
    @EnvironmentObject private var profile: SkinProfileStore
    @ObservedObject private var auth = FirebaseAuthService.shared
    @State private var saved: SavedPersonalAnalysis?

    private var request: AnalysisRequestPayload? {
        guard let normalizer = try? IngredientNormalizer(catalog: .loadBundled()) else { return nil }
        let names = Dictionary(uniqueKeysWithValues: steps.map { ($0.id.uuidString, $0.title) })
        return PersonalAnalysisInput.make(steps: steps, period: period, normalizer: normalizer,
            allergies: profile.profile.ingredientAllergens.analysisPayload,
            research: ResearchContext.make(profile: profile.profile, names: names))
    }
    private var state: RoutineConfidenceState {
        guard let routine else { return .notAnalyzed }
        guard let request, let normalizer = try? IngredientNormalizer(catalog: .loadBundled()) else { return .needsUpdating }
        return RoutineConfidence.state(saved: saved, routineID: routine.id, request: request,
            names: Dictionary(uniqueKeysWithValues: steps.map { ($0.id.uuidString, $0.title) }),
            catalogVersion: normalizer.catalogVersion, steps: steps)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().overlay(AppTheme.Semantic.lineHairline)
            Text("Analysis confidence").font(.headline)
            if activity == .analyzing {
                HStack { ProgressView(); Text("Analyzing…").font(.subheadline) }
                    .accessibilityElement(children: .combine)
            } else if activity == .failed && state != .needsUpdating {
                Text("Analysis failed. Open analysis to retry.").font(.subheadline)
            } else {
                switch state {
                case .rated(let confidence): RoutineConfidenceLabel(confidence: confidence)
                case .needsUpdating: Text("Needs updating").font(.subheadline)
                case .notAnalyzed: Text("Not analyzed").font(.subheadline)
                }
            }
            Button(action: open) {
                Text(activity == .failed ? "Retry analysis →" : state == .notAnalyzed ? "Analyze routine →" : "View analysis →")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.Semantic.inkBrand)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(state == .notAnalyzed ? "Analyze routine" : "View analysis") for \(routine?.name ?? period.rawValue)")
            .accessibilityIdentifier("home.viewRoutineAnalysis")
        }
        .foregroundStyle(AppTheme.Semantic.inkPrimary)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.Semantic.surfaceRaised, in: RoundedRectangle(cornerRadius: 12))
        .task(id: routine?.id) { reload() }
        .onChange(of: refresh) { _, _ in reload() }
        .onChange(of: auth.apiSessionRevision) { _, _ in reload() }
    }
    private func reload() { saved = routine.flatMap { store.load(routineID: $0.id) } }
}
