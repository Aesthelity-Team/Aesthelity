import SwiftUI

/// An assessment is tied to the displayed routine inputs and signed-in session.
struct RoutineAnalysisView: View {
    let routineName: String
    let steps: [RoutineStepItem]
    var routineID: UUID? = nil
    var period: RoutinePeriod = .am
    @ObservedObject var routines: RoutineStore = .shared
    let onDismiss: () -> Void
    var onAnalysisActivity: (RoutineAnalysisActivity?) -> Void = { _ in }
    @EnvironmentObject private var products: ManualProductStore
    @ObservedObject private var auth = FirebaseAuthService.shared
    @EnvironmentObject private var profileStore: SkinProfileStore
    @State private var showSignIn = false
    @State private var task: Task<Void, Never>?
    @State private var operation = UUID()
    @State private var busy = false
    @State private var result: SavedPersonalAnalysis?
    @State private var verificationRefreshKey: Data?
    @State private var message: String?
    @State private var needsSignIn = false
    @State private var saveNote: String?
    @State private var savedAnalysisNeedsUpdating = false
    @State private var clashAlert: IngredientClashAlert?
    /// Ingredient lists the person asked for, by product. Nothing is requested until a button is tapped.
    @State private var explained: [String: IngredientExplanationProduct] = [:]
    @State private var explanationDisclaimer: String?
    @State private var loadingProductIDs: Set<String> = []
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
                            VStack(alignment: .leading, spacing: 6) {
                                AnalysisProgressBar()
                                Text("Checking your routine against our rules and researching trusted sources for anything the rules don't cover. The first time can take up to a minute.")
                                    .font(.system(size: 12))
                                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .accessibilityElement(children: .combine)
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
                        if let confidence = RoutineConfidence.evaluate(result) {
                            RoutineConfidenceBreakdown(confidence: confidence)
                        } else {
                            Text("Analysis confidence needs updating. Analyze again to include the information needed for a rating.")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.Semantic.inkSecondary)
                        }
                        PersonalAnalysisResultView(
                            result: result.response,
                            names: result.productNames,
                            skinType: profileStore.profile.skinType?.title
                        )
                        IngredientExplanationsSection(
                            products: result.request.products.map(\.productID),
                            names: result.productNames,
                            explained: explained,
                            disclaimer: explanationDisclaimer,
                            busy: explanationBusy,
                            loadingIDs: loadingProductIDs,
                            message: explanationMessage,
                            load: { productID in loadExplanations(for: result, productID: productID) }
                        )
                        analysisStatusLine(result)
                    } else if savedAnalysisNeedsUpdating && !busy {
                        Text("Needs updating. This routine or its analysis inputs have changed. Analyze again for current confidence.")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.Semantic.inkSecondary)
                    } else if !busy && message == nil {
                        Text("No compatibility assessment has been generated for this routine.")
                            .font(.system(size: 13))
                            .foregroundStyle(AppTheme.Semantic.inkSecondary)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 20)
            }
            .accessibilityIdentifier("routine-analysis-scroll")
        }
        .background(AppTheme.Semantic.surfaceBase.ignoresSafeArea())
        .sheet(isPresented: $showSignIn) {
            AuthSignInView(onSuccess: { showSignIn = false }, onContinueWithoutAccount: { showSignIn = false })
        }
        .alert(
            clashAlert?.title ?? "",
            isPresented: Binding(get: { clashAlert != nil }, set: { if !$0 { clashAlert = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text((clashAlert?.message ?? "") + "\n\nYou can turn these alerts off in Settings > Notifications.")
        }
        .onChange(of: inputKey) { _, newKey in
            if let expected = verificationRefreshKey, newKey == expected {
                verificationRefreshKey = nil
            } else { invalidate() }
        }
        .onChange(of: allergyPayload) { _, _ in invalidate() }
        .onChange(of: researchContext) { _, _ in invalidate() }
        .onChange(of: currentRoutine?.period ?? period) { _, _ in invalidate() }
        .onChange(of: auth.apiSessionRevision) { _, _ in invalidate(); autoLoad() }
        .onChange(of: auth.userId) { _, _ in invalidate(); autoLoad() }
        .onChange(of: auth.isAnonymous) { _, _ in invalidate(); autoLoad() }
        .task { autoLoad() }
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
        let selectedRoutine = currentRoutine
        let selectedPeriod = currentRoutine?.period ?? period
        let selectedAllergies = allergyPayload
        let selectedProfile = profileStore.profile
        if action == .analyze { result = nil; onAnalysisActivity(.analyzing) }
        task = Task { @MainActor in
            defer { if operation == id { busy = false } }
            do {
                let normalizer = try IngredientNormalizer(catalog: .loadBundled())
                let names = Dictionary(uniqueKeysWithValues: selectedSteps.map { ($0.id.uuidString, $0.title) })
                let payload = PersonalAnalysisInput.make(
                    steps: selectedSteps, period: selectedPeriod, normalizer: normalizer, allergies: selectedAllergies,
                    research: ResearchContext.make(profile: selectedProfile, names: names))
                // Only show a saved result for exactly this routine as it is now; otherwise show nothing.
                func matches(_ saved: SavedPersonalAnalysis, _ routineID: UUID) -> Bool {
                    saved.matches(routineID: routineID, request: payload, names: names,
                                  catalogVersion: normalizer.catalogVersion, steps: selectedSteps)
                }
                let value: SavedPersonalAnalysis
                var note: String?
                var allowedInputKey = key
                switch action {
                case .analyze:
                    let api = try AccountDataAPI.configured()
                    let response = try await api.analyze(payload, catalogVersion: normalizer.catalogVersion)
                    try api.checkSession()
                    guard operation == id, key == inputKey else { return }
                    let refreshed = try PersonalAnalysisInput.refreshingVerifiedSteps(selectedSteps, request: payload, response: response)
                    var savedRequest = payload
                    if let original = selectedRoutine, currentRoutine == original, refreshed != selectedSteps {
                        var updated = original
                        updated.steps = refreshed
                        let encoder = JSONEncoder()
                        encoder.outputFormatting = [.sortedKeys]
                        let refreshKey = try encoder.encode(refreshed)
                        do {
                            verificationRefreshKey = refreshKey
                            try routines.update(updated)
                            allowedInputKey = refreshKey
                            savedRequest = PersonalAnalysisInput.make(steps: refreshed, period: selectedPeriod,
                                normalizer: normalizer, allergies: selectedAllergies,
                                research: ResearchContext.make(profile: selectedProfile, names: names))
                        } catch {
                            verificationRefreshKey = nil
                            note = "The assessment completed, but refreshed ingredient identities could not be saved to this routine."
                        }
                    }
                    value = SavedPersonalAnalysis(schemaVersion: 1, routineID: routineID ?? UUID(), request: savedRequest,
                                                  response: response, productNames: names, savedAt: Date(),
                                                  confidenceInputKey: PersonalAnalysisInput.confidenceKey(
                                                    allowedInputKey == key ? selectedSteps : refreshed))
                    // Kept on this phone, replacing the last one. It goes to the account only with
                    // Save to account. A failed save never hides the result.
                    if routineID != nil {
                        do {
                            try routines.analyses.save(value)
                            if note == nil { note = "Saved on this phone. Use Save to account in Settings to keep a copy in your account." }
                        } catch {
                            note = "This analysis could not be saved on this phone."
                        }
                    }
                case .autoLoad:
                    guard let routineID else { return }
                    let local = routines.analyses.load(routineID: routineID)
                    if let local, matches(local, routineID) {
                        value = local
                        note = "Saved on this phone."
                    } else {
                        savedAnalysisNeedsUpdating = local != nil
                        // An analysis saved to the account earlier (for example, before a sign-out).
                        let api = try AccountDataAPI.configured()
                        let loaded = try await api.load("analyses", id: routineID.uuidString, as: SavedPersonalAnalysis.self)
                        try api.checkSession()
                        guard matches(loaded, routineID) else { return }
                        try? routines.analyses.save(loaded)
                        value = loaded
                        note = "Saved to your account."
                    }
                }
                guard operation == id, allowedInputKey == inputKey else { return }
                result = value
                if action == .analyze { onAnalysisActivity(nil) }
                savedAnalysisNeedsUpdating = false
                saveNote = note
                // Only a fresh analysis raises the pop-up; reopening a saved one stays quiet.
                if action == .analyze, IngredientClashAlert.isEnabled(RoutineReminderPolicy.currentPreferences()) {
                    clashAlert = IngredientClashAlert(response: value.response, productNames: value.productNames)
                }
            } catch is CancellationError {
                if operation == id, action == .analyze { onAnalysisActivity(nil) }
            } catch {
                // Loading a saved result stays silent. Only a requested analysis reports problems.
                guard operation == id, action == .analyze else { return }
                message = error.localizedDescription
                onAnalysisActivity(.failed)
                needsSignIn = (error as? APIClientError) == .signInRequired
            }
        }
    }

    /// Only runs when the person taps a button. `productID` nil means every product that is not loaded yet.
    /// The backend saves each finished list, so asking again for the same product is instant and free.
    private func loadExplanations(for saved: SavedPersonalAnalysis, productID: String? = nil) {
        let wanted = IngredientExplanationInput.products(from: saved.request).filter { product in
            if let productID { return product.productID == productID }
            return explained[product.productID] == nil
        }
        guard !wanted.isEmpty, !explanationBusy else { return }
        explanationTask?.cancel()
        let id = operation
        explanationBusy = true
        loadingProductIDs = Set(wanted.map(\.productID))
        explanationMessage = nil
        let skin = ExplanationSkin(skinType: profileStore.profile.skinType?.title)
        let flagged = WhatToChange.flaggedIngredients(in: saved.response.findings)
        explanationTask = Task { @MainActor in
            defer {
                if operation == id {
                    explanationBusy = false
                    loadingProductIDs = []
                }
            }
            do {
                let api = try AccountDataAPI.configured()
                let value = try await api.explainIngredients(products: wanted, skin: skin, flagged: flagged)
                try api.checkSession()
                guard operation == id else { return }
                for product in value.products { explained[product.productID] = product }
                explanationDisclaimer = value.disclaimer
            } catch is CancellationError {
            } catch {
                guard operation == id else { return }
                explanationMessage = error.localizedDescription
            }
        }
    }

    private func invalidate() {
        if busy { onAnalysisActivity(nil) }
        if result != nil { savedAnalysisNeedsUpdating = true }
        verificationRefreshKey = nil
        task?.cancel()
        explanationTask?.cancel()
        saveNote = nil
        explained = [:]
        explanationDisclaimer = nil
        loadingProductIDs = []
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
    let explained: [String: IngredientExplanationProduct]
    let disclaimer: String?
    let busy: Bool
    let loadingIDs: Set<String>
    let message: String?
    /// nil asks for every product that is not loaded yet.
    let load: (String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("What's in these products?")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(AppTheme.Semantic.inkPrimary)
            Text("Choose a product to see what's in it. Each list is looked up once and saved, so opening it again is instant.")
                .font(.system(size: 12))
                .foregroundStyle(AppTheme.Semantic.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(products, id: \.self) { productID in
                if let product = explained[productID] {
                    productBlock(productID, product)
                } else {
                    HStack(spacing: 10) {
                        Text(names[productID] ?? productID)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(AppTheme.Semantic.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(action: { load(productID) }) {
                            HStack(spacing: 6) {
                                if loadingIDs.contains(productID) { ProgressView().controlSize(.small).tint(.white) }
                                Text(loadingIDs.contains(productID) ? "Loading…" : "See ingredients")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(AppTheme.Semantic.inkBrand.opacity(busy ? 0.5 : 1))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                        .accessibilityIdentifier("explain-ingredients-\(productID)")
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AppTheme.Semantic.surfaceBase)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            if products.count > 1, products.contains(where: { explained[$0] == nil }) {
                Button(action: { load(nil) }) {
                    Text("Explain all products")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(AppTheme.Semantic.inkBrand)
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .accessibilityIdentifier("explain-all-ingredients")
            }
            if let disclaimer, !explained.isEmpty {
                Text(disclaimer)
                    .font(.system(size: 11))
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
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
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(AppTheme.Semantic.inkPrimary)
            if let product, !product.groups.isEmpty {
                Text(product.overview)
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
                ForEach(product.groups) { group in
                    let focused = group.ingredients.filter(\.isFocus)
                    if !focused.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(group.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AppTheme.Semantic.inkBrand)
                        ForEach(focused) { ingredient in
                            HStack(alignment: .top, spacing: 10) {
                            IngredientThumb(groupID: group.groupID)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(ingredient.name)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(AppTheme.Semantic.inkPrimary)
                                    if ingredient.isFlagged {
                                        Text("Flagged above")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .foregroundStyle(AppTheme.Semantic.inkPrimary)
                                            .background(Color.orange.opacity(0.18), in: Capsule())
                                    }
                                }
                                Text(ingredient.summary)
                                    .font(.system(size: 13))
                                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if !ingredient.detail.isEmpty {
                                    Text(ingredient.detail)
                                        .font(.system(size: 13))
                                        .foregroundStyle(AppTheme.Semantic.inkBrand)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                IngredientConcernsView(concerns: ingredient.concerns)
                                Text(ingredient.sourceNote)
                                    .font(.system(size: 10))
                                    .italic()
                                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .accessibilityIdentifier("ingredient-explanation-\(ingredient.id)")
                        }
                    }
                    }
                }
                let others = product.groups.flatMap(\.ingredients).filter { !$0.isFocus }.map(\.name)
                if !others.isEmpty {
                    Text("Also in this product: " + others.joined(separator: ", ") + ".")
                        .font(.system(size: 12))
                        .foregroundStyle(AppTheme.Semantic.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("ingredient-others-\(productID)")
                }
                if let identified = product.identifiedIngredients, !identified.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Identified by AI")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AppTheme.Semantic.inkBrand)
                        Text("These names were not directly matched to our ingredient catalog, so AI identified them. They are not verified catalog matches.")
                            .font(.system(size: 11))
                            .foregroundStyle(AppTheme.Semantic.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(identified) { item in
                            HStack(alignment: .top, spacing: 10) {
                                IngredientThumb(groupID: "other")
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.name)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(AppTheme.Semantic.inkPrimary)
                                    if item.originalText.lowercased() != item.name.lowercased() {
                                        Text("On the label: \(item.originalText)")
                                            .font(.system(size: 11))
                                            .foregroundStyle(AppTheme.Semantic.inkSecondary)
                                    }
                                    if let summary = item.summary, !summary.isEmpty {
                                        Text(summary)
                                            .font(.system(size: 13))
                                            .foregroundStyle(AppTheme.Semantic.inkSecondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    IngredientConcernsView(concerns: item.concerns)
                                    Text("Resolved by AI, not directly mapped to our catalog. \(item.confidenceLabel).")
                                        .font(.system(size: 10))
                                        .italic()
                                        .foregroundStyle(AppTheme.Semantic.inkSecondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .accessibilityIdentifier("ingredient-identified-\(item.id)")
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

/// A small placeholder picture for an ingredient, chosen by what the ingredient does. Real photos of ingredients
/// do not exist for most of them, so this keeps every card the same shape until product photos are added.
private struct IngredientThumb: View {
    let groupID: String

    private var symbol: String {
        switch groupID {
        case "active": return "sparkles"
        case "soothing": return "leaf.fill"
        case "moisturizing": return "drop.fill"
        case "conditioning": return "heart.fill"
        case "protective": return "shield.fill"
        case "cleansing": return "humidity.fill"
        case "preservative": return "clock.fill"
        case "texture": return "square.stack.3d.up.fill"
        case "fragrance": return "wind"
        default: return "ellipsis.circle.fill"
        }
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(AppTheme.Semantic.inkBrand)
            .frame(width: 34, height: 34)
            .background(AppTheme.Semantic.inkBrand.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// "Source: publisher" that opens the page, so a reader can check where a note came from.
private struct IngredientSourceLine: View {
    let source: IngredientSourceLink?

    var body: some View {
        if let source, let publisher = source.publisher, !publisher.isEmpty {
            let note = (source.checked ?? false) ? "" : " (page not verified)"
            if let text = source.url, let url = URL(string: text), url.scheme == "https" {
                Link(destination: url) {
                    Text("Source: \(publisher)\(note)")
                        .font(.system(size: 11))
                        .underline()
                        .foregroundStyle(AppTheme.Semantic.inkBrand)
                }
            } else {
                Text("Source: \(publisher)\(note)")
                    .font(.system(size: 11))
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
            }
        }
    }
}

/// Under each description: whether sources say the ingredient may clog pores, cause breakouts or dry the skin,
/// how common that is when a source says, and a reviewer's own statement when there is one.
private struct IngredientConcernsView: View {
    let concerns: IngredientConcerns?

    var body: some View {
        if let concerns, concerns.status != "not-checked" {
            VStack(alignment: .leading, spacing: 5) {
                if let items = concerns.items, !items.isEmpty {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.label)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .foregroundStyle(AppTheme.Semantic.inkPrimary)
                                .background(Color.orange.opacity(0.18), in: Capsule())
                            Text(item.note)
                                .font(.system(size: 12))
                                .foregroundStyle(AppTheme.Semantic.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if let common = item.howCommon, !common.isEmpty {
                                Text("How common: \(common)")
                                    .font(.system(size: 12))
                                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            IngredientSourceLine(source: item.source)
                        }
                    }
                } else if let message = concerns.message, !message.isEmpty {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.Semantic.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let assessment = concerns.assessment {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(assessment.publisher ?? "A reviewer") says: \u{201C}\(assessment.quote)\u{201D}")
                            .font(.system(size: 12))
                            .foregroundStyle(AppTheme.Semantic.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        IngredientSourceLine(source: assessment.source)
                        if let disclaimer = assessment.disclaimer, !disclaimer.isEmpty {
                            Text(disclaimer)
                                .font(.system(size: 10))
                                .italic()
                                .foregroundStyle(AppTheme.Semantic.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(.top, 2)
        }
    }
}

/// Shared layout for personal analysis findings.
private struct PersonalAnalysisResultView: View {
    let result: AnalysisResponsePayload
    let names: [String: String]
    let skinType: String?
    @State private var showDetails = false

    private var top: (cards: [WhatToChangeCard], more: Int) { WhatToChange.topCards(from: result.findings, names: names) }
    private var allCards: [WhatToChangeCard] { WhatToChange.allCards(from: result.findings, names: names) }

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

            Text(WhatToChange.verdict(for: result))
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(AppTheme.Semantic.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("analysis-verdict")
            if let line = WhatToChange.skinLine(skinType: skinType, findings: result.findings) {
                Text(line)
                    .font(.system(size: 13))
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("analysis-skin-line")
            }

            if !top.cards.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("What to change first")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(AppTheme.Semantic.inkPrimary)
                    Text("Red items first, then orange. Each one says why it matters and what you could try.")
                        .font(.system(size: 12))
                        .foregroundStyle(AppTheme.Semantic.inkSecondary)
                }
                ForEach(Array(top.cards.enumerated()), id: \.element.id) { index, card in
                    changeCard(card, detailed: false)
                        .accessibilityIdentifier("what-to-change-\(index)")
                }
                if top.more > 0 {
                    Text("\(top.more) more \(top.more == 1 ? "item is" : "items are") in the full details below.")
                        .font(.system(size: 12))
                        .foregroundStyle(AppTheme.Semantic.inkSecondary)
                }
            }

            // Supported findings come first; what could not be checked follows as one grouped summary.
            if result.hasIncompleteAssessment {
                AnalysisCoverageCard(response: result, productNames: names)
            }

            Text("Products: " + result.productIDs.map { names[$0] ?? $0 }.joined(separator: " · "))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AppTheme.Semantic.inkBrand)
                .fixedSize(horizontal: false, vertical: true)

            if top.cards.isEmpty {
                details
            } else {
                DisclosureGroup(isExpanded: $showDetails) {
                    details.padding(.top, 10)
                } label: {
                    Text("Full details and sources")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(AppTheme.Semantic.inkBrand)
                }
                .accessibilityIdentifier("analysis-full-details")
            }
        }
        .padding(16)
        .background(AppTheme.Semantic.surfaceRaised)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityIdentifier("personal-analysis-result")
    }

    /// Everything the short cards leave out: coverage, every finding with its evidence, and the version footer.
    private var details: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !result.hasIncompleteAssessment {
                AnalysisCoverageCard(response: result, productNames: names)
            }

            if result.showsNoFindings {
                findingCard(
                    title: result.clearTitle,
                    category: "Routine check",
                    explanation: result.clearExplanation
                )
            }

            // The cards at the top already say everything they have to say. Here they only get what is new:
            // the evidence behind them and the View source button. Nothing is repeated.
            let shown = Set(top.cards.map(\.id))
            let extras = top.cards.filter { !$0.sources.isEmpty || !$0.evidenceNotes.isEmpty }
            if !extras.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Evidence behind the cards above")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(AppTheme.Semantic.inkPrimary)
                    ForEach(extras) { card in
                        evidenceBlock(card)
                    }
                }
            }
            // Findings that did not fit in the top three, in the same layout plus their evidence.
            let rest = allCards.filter { !shown.contains($0.id) }
            if !rest.isEmpty {
                Text("Also worth knowing")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(AppTheme.Semantic.inkPrimary)
                ForEach(rest) { card in
                    changeCard(card, detailed: true)
                }
            }
            // Gaps in the check keep their own plain layout.
            ForEach(Array(result.findings.enumerated()).filter { !$0.element.isSupported && !$0.element.isCoverageOnly }, id: \.offset) { _, finding in
                findingCard(
                    title: finding.outcomeTitle,
                    category: finding.categoryID,
                    explanation: finding.explanation,
                    products: finding.affectedProductNames(names),
                    finding: finding
                )
            }

            aboutThisCheck
            Text("Rule version \(result.ruleVersion) · Ingredient catalog v\(result.activeCatalogVersion)")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(AppTheme.Semantic.inkSecondary)
        }
    }

    /// The fine print, sorted into two short lists and collapsed so it never buries the findings.
    @ViewBuilder
    private var aboutThisCheck: some View {
        let notes = AnalysisNotes.make(summary: result.summary, limitations: result.limitations + (result.coverage?.limitations ?? []))
        if !notes.isEmpty {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 12) {
                    if !notes.labelReads.isEmpty {
                        noteList("Label text we had to interpret", notes.labelReads, footer: notes.labelNote)
                    }
                    if !notes.coverage.isEmpty {
                        noteList("What this check covers", notes.coverage, footer: nil)
                    }
                }
                .padding(.top, 8)
            } label: {
                Text("About this check")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppTheme.Semantic.inkBrand)
            }
            .accessibilityIdentifier("about-this-check")
        }
    }

    private func noteList(_ title: String, _ lines: [String], footer: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(AppTheme.Semantic.inkPrimary)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•")
                    Text(line).fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 12))
                .foregroundStyle(AppTheme.Semantic.inkSecondary)
            }
            if let footer {
                Text(footer)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
            }
        }
    }

    /// Only what the top card does not already say: the quote from the source, its limits, and the View source button.
    private func evidenceBlock(_ card: WhatToChangeCard) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(card.outcome.tint).frame(width: 8, height: 8)
                Text(card.headline)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppTheme.Semantic.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(card.evidenceNotes.enumerated()), id: \.offset) { _, note in
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(card.sources.enumerated()), id: \.offset) { _, credit in
                if let url = credit.url {
                    HStack(spacing: 8) {
                        Link(destination: url) {
                            Text("View source")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(AppTheme.Semantic.inkBrand)
                                .clipShape(Capsule())
                        }
                        .accessibilityLabel("View source: \(credit.name)")
                        Text(credit.name)
                            .font(.system(size: 11))
                            .foregroundStyle(AppTheme.Semantic.inkSecondary)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.Semantic.surfaceBase)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityIdentifier("evidence-\(card.id)")
    }

    /// The one layout every finding uses: short bold headline, what you could try, why it matters,
    /// source, products. The full details add the evidence quote and a "View source" button.
    private func changeCard(_ card: WhatToChangeCard, detailed: Bool) -> some View {
        let accent = card.outcome.tint
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(card.headline)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(AppTheme.Semantic.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Text(card.isRed ? "Change first" : "Keep an eye on")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .foregroundStyle(AppTheme.Semantic.inkPrimary)
                    .background(accent.opacity(0.18), in: Capsule())
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("What you could try")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppTheme.Semantic.inkBrand)
                Text(card.action)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(AppTheme.Semantic.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !card.why.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Why it matters")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AppTheme.Semantic.inkSecondary)
                    Text(card.why)
                        .font(.system(size: 13))
                        .foregroundStyle(AppTheme.Semantic.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Source")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
                if card.sources.isEmpty {
                    Text(card.origin == "AI-researched" ? "AI-researched; no source link" : "Aesthelity approved rule")
                        .font(.system(size: 12))
                        .foregroundStyle(AppTheme.Semantic.inkSecondary)
                } else {
                    ForEach(Array(card.sources.enumerated()), id: \.offset) { _, credit in
                        Text(credit.label + (card.origin == "AI-researched" ? " · AI-researched" : ""))
                            .font(.system(size: 12))
                            .foregroundStyle(AppTheme.Semantic.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if detailed, let url = credit.url {
                            Link(destination: url) {
                                Text("View source")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(AppTheme.Semantic.inkBrand)
                                    .clipShape(Capsule())
                            }
                            .accessibilityLabel("View source: \(credit.name)")
                        }
                    }
                }
            }
            if detailed, !card.evidenceNotes.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(card.evidenceNotes.enumerated()), id: \.offset) { _, note in
                        Text(note)
                            .font(.system(size: 11))
                            .foregroundStyle(AppTheme.Semantic.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            let productNames = card.productIDs.map { names[$0] ?? "Product" }.joined(separator: " · ")
            if !productNames.isEmpty {
                Text("In: \(productNames)")
                    .font(.system(size: 11))
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.Semantic.surfaceBase)
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(accent.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(accent.opacity(0.55), lineWidth: 1.5))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityIdentifier("finding-card-\(card.id)")
    }

    private func findingCard(
        title: String,
        category: String,
        explanation: String,
        products: String? = nil,
        finding: AnalysisFindingPayload? = nil
    ) -> some View {
        // No finding means "No recorded conflicts" (green), unless no saved rule applied (neutral).
        let accent = finding?.outcomeTint ?? (result.noRulesApply ? AppTheme.Semantic.inkSecondary : Color.green)
        return VStack(alignment: .leading, spacing: 8) {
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
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(accent.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(accent.opacity(0.55), lineWidth: 1.5))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
