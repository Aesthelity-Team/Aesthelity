import SwiftUI

/// An assessment is tied to the displayed routine inputs and signed-in session.
struct RoutineAnalysisView: View {
    let routineName: String
    let steps: [RoutineStepItem]
    var routineID: UUID? = nil
    var period: RoutinePeriod = .am
    @ObservedObject var routines: RoutineStore = .shared
    let onDismiss: () -> Void
    @EnvironmentObject private var products: ManualProductStore
    @ObservedObject private var auth = FirebaseAuthService.shared
    @EnvironmentObject private var profileStore: SkinProfileStore
    @State private var showDemo = false
    @State private var showSignIn = false
    @State private var task: Task<Void, Never>?
    @State private var operation = UUID()
    @State private var busy = false
    @State private var result: SavedPersonalAnalysis?
    @State private var message: String?
    @State private var needsSignIn = false
    @State private var saveNote: String?
    @State private var explanations: IngredientExplanationsResponse?
    @State private var explanationBusy = false
    @State private var explanationMessage: String?
    @State private var explanationTask: Task<Void, Never>?
    // Allergies come only from the skin profile, so there is one place to set and change them.
    private var allergyPayload: RecordedAllergiesPayload {
        profileStore.profile.ingredientAllergens.analysisPayload
    }

    private var allergySummary: String {
        let allergens = profileStore.profile.ingredientAllergens
        switch allergens.mode {
        case .notRecorded: return "Ingredient allergens: not recorded. Add them in your skin profile so a clear result is possible."
        case .noneKnown: return "Ingredient allergens: no known allergens (from your skin profile)."
        case .specific:
            let count = allergens.ingredientIDs.count
            return "Ingredient allergens: \(count) recorded in your skin profile."
        }
    }

    private var researchContext: ResearchContext {
        let names = Dictionary(uniqueKeysWithValues: currentSteps.map { ($0.id.uuidString, $0.title) })
        return ResearchContext.make(profile: profileStore.profile, names: names)
    }

    private var currentRoutine: RoutineRecord? {
        guard let routineID else { return nil }
        return routines.routines.first { $0.id == routineID }
    }

    private var currentSteps: [RoutineStepItem] {
        let values = routineID == nil ? steps : currentRoutine?.steps ?? []
        return values.map { step in
            guard step.product == nil, let id = step.productId,
                  let product = products.products.first(where: { $0.id == id }) else { return step }
            return RoutineStepItem(id: step.id, stepNumber: step.stepNumber, title: step.title,
                                   subtitle: step.subtitle, state: step.state, hasClash: step.hasClash,
                                   productId: id, product: RoutineProductSnapshot(product))
        }
    }

    private var inputKey: Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(currentSteps)
    }

    var body: some View {
        VStack(spacing: 0) {
            navigationBar
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    routineCard
                    LayeringGuidanceView(steps: currentSteps, period: currentRoutine?.period ?? period)
                    if currentSteps.contains(where: { $0.product?.provenance == "Fictional demo catalog" }) {
                        Text("This routine contains fictional catalog products. Findings for those products are illustrative.")
                            .font(.system(size: 12))
                            .foregroundStyle(AppTheme.Semantic.inkSecondary)
                    }
                    if (try? ProtectedAPIConfiguration.baseURL()) == nil {
                        Text("Personal analysis is awaiting a secure backend connection. Your routine remains on this device.")
                            .font(.system(size: 13))
                            .foregroundStyle(AppTheme.Semantic.inkSecondary)
                    }
                    Text(allergySummary)
                        .font(.system(size: 12))
                        .foregroundStyle(AppTheme.Semantic.inkSecondary)
                        .accessibilityIdentifier("analysis-allergen-summary")
                    if needsSignIn || auth.userId == nil || auth.isAnonymous {
                        Button(action: { showSignIn = true }) {
                            Text("Sign in")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(AppTheme.Semantic.inkBrand)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(AppTheme.Semantic.surfaceRaised)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("personal-analysis-sign-in")
                    }
                    Group {
                        Button(action: { perform(.analyze) }) {
                            HStack(spacing: 8) {
                                if busy { ProgressView().tint(.white) }
                                Text(busy ? "Analyzing…" : (result == nil ? "Analyze routine" : "Analyze again"))
                                    .font(.system(size: 15, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(AppTheme.Semantic.inkBrand)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(busy || currentSteps.isEmpty)
                        .opacity(currentSteps.isEmpty ? 0.5 : 1)
                        .accessibilityIdentifier("run-personal-analysis")
                        if busy {
                            Text("We check your routine against our rules and research trusted sources for what they miss. This can take up to a minute.")
                                .font(.system(size: 12))
                                .foregroundStyle(AppTheme.Semantic.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if let message {
                        Text(message)
                            .font(.system(size: 13))
                            .foregroundStyle(AppTheme.Semantic.inkSecondary)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(AppTheme.Semantic.surfaceRaised)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .accessibilityIdentifier("personal-analysis-message")
                    }
                    if let result {
                        PersonalAnalysisResultView(result: result.response, names: result.productNames)
                        IngredientExplanationsSection(
                            products: result.request.products.map(\.productID),
                            names: result.productNames,
                            explanations: explanations,
                            busy: explanationBusy,
                            message: explanationMessage,
                            load: { loadExplanations(for: result) }
                        )
                        analysisStatusLine(result)
                    } else {
                        Text("No compatibility assessment has been generated for this routine.")
                            .font(.system(size: 13))
                            .foregroundStyle(AppTheme.Semantic.inkSecondary)
                    }
                    Button(action: { showDemo = true }) {
                        Text("Demo / Dev Mode")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(AppTheme.Semantic.inkBrand)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("open-analysis-demo")
                    Text("Explore fictional scenarios using a local demo server or bundled sample findings.")
                        .font(.system(size: 12))
                        .foregroundStyle(AppTheme.Semantic.inkSecondary)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 20)
            }
            .accessibilityIdentifier("routine-analysis-scroll")
        }
        .background(AppTheme.Semantic.surfaceBase.ignoresSafeArea())
        .sheet(isPresented: $showDemo) { LiveAnalysisView(onDismiss: { showDemo = false }) }
        .sheet(isPresented: $showSignIn) {
            AuthSignInView(onSuccess: { showSignIn = false }, onContinueWithoutAccount: { showSignIn = false })
        }
        .onChange(of: inputKey) { _, _ in invalidate() }
        .onChange(of: allergyPayload) { _, _ in invalidate() }
        .onChange(of: researchContext) { _, _ in invalidate() }
        .onChange(of: currentRoutine?.period ?? period) { _, _ in invalidate() }
        .onChange(of: auth.apiSessionRevision) { _, _ in invalidate(); autoLoad() }
        .onChange(of: auth.userId) { _, _ in invalidate(); autoLoad() }
        .onChange(of: auth.isAnonymous) { _, _ in invalidate(); autoLoad() }
        .task { autoLoad() }
        .onChange(of: result?.savedAt) { _, new in
            if new != nil { startFollowUps() }
        }
        .onDisappear { invalidate() }
    }

    /// Whole-unit wording ("2 hours ago"), not a live counter.
    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    /// "Analyzed just now" / "Last analyzed 2 hours ago", plus whether it was saved to the account.
    private func analysisStatusLine(_ saved: SavedPersonalAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if Date().timeIntervalSince(saved.savedAt) < 60 {
                Text("Analyzed just now")
            } else {
                Text("Last analyzed \(Self.relativeFormatter.localizedString(for: saved.savedAt, relativeTo: Date()))")
            }
            if let saveNote { Text(saveNote) }
        }
        .font(.system(size: 12))
        .foregroundStyle(AppTheme.Semantic.inkSecondary)
        .accessibilityIdentifier("personal-analysis-status")
    }

    /// Shows the last saved analysis when the routine has not changed. Silent when there is none.
    private func autoLoad() {
        guard routineID != nil, result == nil, !busy else { return }
        perform(.autoLoad)
    }

    private var navigationBar: some View {
        HStack {
            Button(action: onDismiss) {
                Label("Back", systemImage: "chevron.left")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(AppTheme.Semantic.inkBrand)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("Back")
            .accessibilityLabel("Back")
            Spacer()
            Text("Routine analysis")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(AppTheme.Semantic.inkPrimary)
            Spacer()
            Color.clear.frame(width: 50, height: 18)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) {
            Rectangle().fill(AppTheme.Semantic.lineHairline.opacity(0.7)).frame(height: 1)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(currentRoutine?.name ?? routineName)
                .font(.system(size: 23, weight: .bold))
                .foregroundStyle(AppTheme.Semantic.inkPrimary)
            Text("Analyze the ingredients in this routine. Your analysis is saved and updates when you change the routine. Ingredient allergens come from your skin profile. The first analysis can take 30 seconds to a minute because we research trusted sources. Repeats are faster.")
                .font(.system(size: 14))
                .foregroundStyle(AppTheme.Semantic.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var routineCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Your routine")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(AppTheme.Semantic.inkPrimary)
            if currentSteps.isEmpty {
                Text("Add products to your routine to prepare for analysis.")
                    .font(.system(size: 13))
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
            } else {
                ForEach(currentSteps) { step in
                    Text("\(step.stepNumber). \(step.title)")
                        .font(.system(size: 14))
                        .foregroundStyle(AppTheme.Semantic.inkSecondary)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.Semantic.surfaceRaised)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private enum Action { case analyze, autoLoad }

    private func perform(_ action: Action) {
        task?.cancel()
        let id = UUID()
        operation = id
        busy = action == .analyze
        message = nil
        saveNote = nil
        needsSignIn = false
        let key = inputKey
        let selectedSteps = currentSteps
        let selectedPeriod = currentRoutine?.period ?? period
        let selectedAllergies = allergyPayload
        let selectedProfile = profileStore.profile
        if action == .analyze { result = nil }
        task = Task { @MainActor in
            defer { if operation == id { busy = false } }
            do {
                let api = try AccountDataAPI.configured()
                let normalizer = try IngredientNormalizer(catalog: .loadBundled())
                let names = Dictionary(uniqueKeysWithValues: selectedSteps.map { ($0.id.uuidString, $0.title) })
                let payload = PersonalAnalysisInput.make(
                    steps: selectedSteps, period: selectedPeriod, normalizer: normalizer, allergies: selectedAllergies,
                    research: ResearchContext.make(profile: selectedProfile, names: names))
                let value: SavedPersonalAnalysis
                var note: String?
                switch action {
                case .analyze:
                    let response = try await api.analyze(payload, catalogVersion: normalizer.catalogVersion)
                    value = SavedPersonalAnalysis(schemaVersion: 1, routineID: routineID ?? UUID(), request: payload,
                                                  response: response, productNames: names, savedAt: Date())
                    // Each analysis replaces the saved one. A failed save never hides the result.
                    if let routineID {
                        do {
                            try await api.save(value, kind: "analyses", id: routineID.uuidString)
                            note = "Saved to your account."
                        } catch {
                            note = "This analysis could not be saved to your account."
                        }
                    }
                case .autoLoad:
                    guard let routineID else { return }
                    let loaded = try await api.load("analyses", id: routineID.uuidString, as: SavedPersonalAnalysis.self)
                    // Only show a saved result for exactly this routine; otherwise show nothing.
                    guard loaded.schemaVersion == 1, loaded.routineID == routineID,
                          loaded.request == payload, loaded.productNames == names else { return }
                    try AccountDataAPI.validate(loaded.response, for: payload, catalogVersion: normalizer.catalogVersion)
                    value = loaded
                    note = "Saved to your account."
                }
                try api.checkSession()
                guard operation == id, key == inputKey else { return }
                result = value
                saveNote = note
            } catch is CancellationError {
            } catch {
                // Loading a saved result stays silent. Only a requested analysis reports problems.
                guard operation == id, action == .analyze else { return }
                message = error.localizedDescription
                needsSignIn = (error as? APIClientError) == .signInRequired
            }
        }
    }

    /// After a result appears (new or saved), load the ingredient explanations without a button press.
    private func startFollowUps() {
        guard let saved = result else { return }
        if explanations == nil, !explanationBusy { loadExplanations(for: saved) }
    }

    private func loadExplanations(for saved: SavedPersonalAnalysis) {
        explanationTask?.cancel()
        let id = operation
        explanationBusy = true
        explanationMessage = nil
        let products = IngredientExplanationInput.products(from: saved.request)
        explanationTask = Task { @MainActor in
            defer { if operation == id { explanationBusy = false } }
            do {
                let api = try AccountDataAPI.configured()
                let value = try await api.explainIngredients(products: products)
                try api.checkSession()
                guard operation == id else { return }
                explanations = value
            } catch is CancellationError {
            } catch {
                guard operation == id else { return }
                explanationMessage = error.localizedDescription
            }
        }
    }

    private func invalidate() {
        task?.cancel()
        explanationTask?.cancel()
        saveNote = nil
        explanations = nil
        explanationBusy = false
        explanationMessage = nil
        operation = UUID()
        busy = false
        result = nil
        message = nil
        needsSignIn = false
    }
}

/// "What's in these products?": one block per product, grouped by purpose, one line each with "see more" on tap.
private struct IngredientExplanationsSection: View {
    let products: [String]
    let names: [String: String]
    let explanations: IngredientExplanationsResponse?
    let busy: Bool
    let message: String?
    let load: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("What's in these products?")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(AppTheme.Semantic.inkPrimary)
            if let explanations {
                ForEach(products, id: \.self) { productID in
                    productBlock(productID, explanations.products.first { $0.productID == productID })
                }
                Text(explanations.disclaimer)
                    .font(.system(size: 11))
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
            } else {
                Text("Get a short, plain-language explanation of each ingredient, product by product.")
                    .font(.system(size: 13))
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
                Button(action: load) {
                    HStack(spacing: 8) {
                        if busy { ProgressView().tint(.white) }
                        Text(busy ? "Loading…" : "Explain the ingredients")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(AppTheme.Semantic.inkBrand)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .accessibilityIdentifier("explain-ingredients")
            }
            if let message {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.Semantic.surfaceRaised)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityIdentifier("ingredient-explanations-section")
    }

    @ViewBuilder
    private func productBlock(_ productID: String, _ product: IngredientExplanationProduct?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(names[productID] ?? productID)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(AppTheme.Semantic.inkPrimary)
            if let product, !product.groups.isEmpty {
                Text(product.overview)
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
                ForEach(product.groups) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(group.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AppTheme.Semantic.inkBrand)
                        ForEach(group.ingredients) { ingredient in
                            DisclosureGroup {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(ingredient.detail)
                                        .font(.system(size: 12))
                                    Text(ingredient.sourceNote)
                                        .font(.system(size: 11))
                                        .italic()
                                }
                                .foregroundStyle(AppTheme.Semantic.inkSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ingredient.name)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(AppTheme.Semantic.inkPrimary)
                                    Text(ingredient.summary)
                                        .font(.system(size: 13))
                                        .foregroundStyle(AppTheme.Semantic.inkSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .tint(AppTheme.Semantic.inkBrand)
                            .accessibilityIdentifier("ingredient-explanation-\(ingredient.id)")
                        }
                    }
                }
                if let unmatched = product.unmatchedTexts, !unmatched.isEmpty {
                    Text("Not recognized: \(unmatched.joined(separator: ", ")).")
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.Semantic.inkSecondary)
                }
            } else {
                Text("No ingredient list was available for this product.")
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.Semantic.surfaceBase)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityIdentifier("ingredient-explanations-\(productID)")
    }
}

/// Same layout as the Demo / Dev Mode result so both screens read alike.
private struct PersonalAnalysisResultView: View {
    let result: AnalysisResponsePayload
    let names: [String: String]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Analysis result")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(AppTheme.Semantic.inkPrimary)
                Spacer()
                Text(result.checkStatusLabel)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppTheme.Semantic.inkPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(result.hasIncompleteAssessment ? Color.orange.opacity(0.16) : AppTheme.Semantic.inkBrand.opacity(0.12))
                    .clipShape(Capsule())
            }

            AnalysisCoverageCard(response: result)

            Text("Products: " + result.productIDs.map { names[$0] ?? $0 }.joined(separator: " · "))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AppTheme.Semantic.inkBrand)
                .fixedSize(horizontal: false, vertical: true)

            if result.showsNoFindings {
                findingCard(
                    title: AnalysisResponsePayload.noFindingsTitle,
                    category: "Routine check",
                    explanation: AnalysisResponsePayload.noFindingsExplanation
                )
            }

            ForEach(Array(result.findings.enumerated()), id: \.offset) { _, finding in
                findingCard(
                    title: finding.outcomeTitle,
                    category: finding.categoryID,
                    explanation: finding.explanation,
                    products: finding.affectedProductNames(names),
                    finding: finding
                )
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Rule version \(result.ruleVersion) · Ingredient catalog v\(result.activeCatalogVersion)")
                    .font(.system(size: 11, weight: .medium))
                if let summary = result.summary {
                    Text(summary)
                        .font(.system(size: 11))
                }
                ForEach(Array((result.limitations + (result.coverage?.limitations ?? [])).enumerated()), id: \.offset) { _, limitation in
                    Text(limitation)
                        .font(.system(size: 11))
                }
            }
            .foregroundStyle(AppTheme.Semantic.inkSecondary)
            .padding(.top, 3)
        }
        .padding(16)
        .background(AppTheme.Semantic.surfaceRaised)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityIdentifier("personal-analysis-result")
    }

    private func findingCard(
        title: String,
        category: String,
        explanation: String,
        products: String? = nil,
        finding: AnalysisFindingPayload? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(AppTheme.Semantic.inkPrimary)
                Spacer()
                if let finding {
                    AnalysisFindingBadge(finding: finding)
                }
            }
            Text(finding?.ruleStatus == .known(.aiAssisted)
                 ? "AI-researched from trusted sources"
                 : category.replacingOccurrences(of: "-", with: " ").capitalized)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppTheme.Semantic.inkBrand)
            Text(explanation)
                .font(.system(size: 14))
                .foregroundStyle(AppTheme.Semantic.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let finding {
                if let products, !products.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(finding.affectedProductTitle).font(.system(size: 11, weight: .semibold))
                        Text(products).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
                }
                AnalysisFindingDetails(finding: finding)
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.Semantic.surfaceBase)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
