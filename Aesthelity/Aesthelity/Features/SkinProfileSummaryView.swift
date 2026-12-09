import SwiftUI

extension SkinProfile.SkinType {
    var displayName: String { rawValue.capitalized }
}

extension SkinProfile.Concern {
    var displayName: String {
        switch self {
        case .acneProne: return "Acne prone"
        case .sensitivityAndRedness: return "Sensitivity & redness"
        case .barrierRepair: return "Barrier repair"
        case .fineLines: return "Anti-aging / fine lines"
        case .drynessAndHydration: return "Dryness & hydration"
        case .darkSpots: return "Hyperpigmentation & dark spots"
        case .oilControlAndPores: return "Oil control & pores"
        case .unevenTexture: return "Uneven texture"
        }
    }
}

extension SkinProfile {
    var concernSummary: String {
        let selected = Concern.allCases.filter { concerns.contains($0) }
        return selected.isEmpty ? "None provided" : selected.map(\.displayName).joined(separator: ", ")
    }

    var statusText: String {
        switch setupStatus {
        case .notStarted: return "Profile incomplete — setup not completed"
        case .skipped: return "Profile incomplete — setup skipped"
        case .completed: return "Profile setup completed"
        }
    }
}

/// Lets a person record allergens by choosing from catalog ingredients, so every
/// recorded allergen is a known ingredient the analysis can check.
struct AllergenSelectionView: View {
    @Binding var mode: RecordedAllergens.Mode
    @Binding var ingredientIDs: Set<String>
    let choices: [CanonicalIngredient]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Ingredient allergens", selection: $mode) {
                Text("Not recorded").tag(RecordedAllergens.Mode.notRecorded)
                Text("No known allergens").tag(RecordedAllergens.Mode.noneKnown)
                Text("Specific ingredients").tag(RecordedAllergens.Mode.specific)
            }
            .pickerStyle(.menu)
            .tint(AppTheme.Semantic.inkBrand)
            .accessibilityIdentifier("allergen-mode")
            if mode == .specific {
                DisclosureGroup {
                    ForEach(choices) { ingredient in
                        Toggle(ingredient.name, isOn: Binding(
                            get: { ingredientIDs.contains(ingredient.id) },
                            set: { isOn in
                                if isOn { ingredientIDs.insert(ingredient.id) } else { ingredientIDs.remove(ingredient.id) }
                            }
                        ))
                        .accessibilityIdentifier("allergen-\(ingredient.id)")
                    }
                } label: {
                    Text("Choose ingredients (\(ingredientIDs.count) selected)")
                        .foregroundStyle(AppTheme.Semantic.inkBrand)
                }
                .tint(AppTheme.Semantic.inkBrand)
            }
        }
    }
}

/// The profile fields shared by first-run setup and the standalone Settings editor.
struct SkinProfileCustomizationForm: View {
    @Binding var draft: SkinProfileDraft
    var saveError: String?
    @State private var allergenChoices: [CanonicalIngredient] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Your skin profile").font(.title.bold())
            Text("Choose what you want to share. You can leave any section empty.")
                .font(.subheadline).foregroundStyle(Color(hex: "#625478"))
            if let saveError {
                Text(saveError).font(.subheadline).foregroundStyle(Color(hex: "#B3302C"))
            }
            Text("Skin type").font(.headline)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(SkinProfile.SkinType.allCases, id: \.self) { type in
                    choice(type.displayName, selected: draft.skinType == type, id: "skin-type-\(type.rawValue)") {
                        draft.skinType = draft.skinType == type ? nil : type
                    }
                }
            }
            Text("Concerns").font(.headline)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(SkinProfile.Concern.allCases, id: \.self) { concern in
                    choice(concern.displayName, selected: draft.concerns.contains(concern), id: "concern-\(concern.rawValue)") {
                        if draft.concerns.contains(concern) {
                            draft.concerns.remove(concern)
                        } else {
                            draft.concerns.insert(concern)
                        }
                    }
                }
            }
            Text("Ingredient allergens").font(.headline)
            Text("Only ingredients you choose here are treated as recorded allergies. If you are unsure, leave this as Not recorded: an unanswered question keeps an analysis incomplete instead of showing a clear result.")
                .font(.caption).foregroundStyle(Color(hex: "#625478"))
            AllergenSelectionView(mode: $draft.allergenMode, ingredientIDs: $draft.allergenIDs,
                                  choices: allergenChoices)
        }
        .foregroundStyle(Color(hex: "#1A1628"))
        .onAppear {
            guard allergenChoices.isEmpty else { return }
            allergenChoices = ((try? IngredientAliasCatalog.loadBundled())?.ingredients ?? [])
                .sorted { $0.name < $1.name }
        }
    }

    private func choice(_ title: String, selected: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .frame(width: 22, height: 22)
                Text(title).frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.subheadline)
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 84, maxHeight: 84, alignment: .leading)
            .background(Color.white.opacity(0.9))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(selected ? Color(hex: "#7C83BC") : Color(hex: "#D8CFF0"), lineWidth: selected ? 2 : 1))
        }
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Edits skin preferences without taking the person through first-run navigation or sign-up.
struct SkinProfileEditorView: View {
    @EnvironmentObject private var profileStore: SkinProfileStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft = SkinProfileDraft()
    @State private var didLoadProfile = false
    @State private var saveError: String?
    private let ingredientLookup = Result { try IngredientNormalizer(catalog: .loadBundled()) }

    private var normalizer: IngredientNormalizer? { try? ingredientLookup.get() }
    private var ingredientLookupError: String? {
        if case .failure(let error) = ingredientLookup { return error.localizedDescription }
        return nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                SkinProfileCustomizationForm(draft: $draft, saveError: saveError ?? ingredientLookupError)
                    .padding(.horizontal, 24)
                    .padding(.top, 20)
                    .padding(.bottom, 32)
            }
            .navigationTitle("Edit skin profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("skin-profile-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: saveProfile)
                        .disabled(!didLoadProfile)
                        .accessibilityIdentifier("skin-profile-save")
                }
            }
            .tint(AppTheme.Semantic.inkBrand)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbarColorScheme(.light, for: .navigationBar)
            .onAppear(perform: loadProfile)
        }
        .background {
            ZStack {
                Image("startup_sky_bg")
                    .resizable()
                    .scaledToFill()
                    .ignoresSafeArea()
                LinearGradient(
                    colors: [Color.white.opacity(0.15), .clear, Color(hex: "#1A1628").opacity(0.12)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()
            }
        }
        .foregroundStyle(Color(hex: "#1A1628"))
        .presentationDetents([.large])
    }

    private func loadProfile() {
        guard !didLoadProfile else { return }
        let profile = profileStore.profile
        draft = SkinProfileDraft(
            skinType: profile.skinType,
            concerns: profile.concerns,
            allergenMode: profile.ingredientAllergens.mode,
            allergenIDs: Set(profile.ingredientAllergens.ingredientIDs),
            preservedAvoidedIngredients: profile.avoidedIngredients
        )
        didLoadProfile = true
    }

    private func saveProfile() {
        guard let normalizer else {
            saveError = ingredientLookupError ?? "Ingredient reference data could not be loaded."
            return
        }
        switch draft.submit(using: normalizer) {
        case .invalid(let errors):
            saveError = errors.first?.message ?? "Check your profile choices and try again."
        case .completed(let profile):
            do {
                try profileStore.save(profile)
                dismiss()
            } catch {
                saveError = "Your profile could not be saved. Please try again."
            }
        }
    }
}

struct SkinProfileSummaryView: View {
    let profile: SkinProfile
    private let ingredientLookup = Result { try IngredientNormalizer(catalog: .loadBundled()) }
    private var normalizer: IngredientNormalizer? { try? ingredientLookup.get() }
    private var ingredientLookupError: String? {
        if case .failure(let error) = ingredientLookup { return error.localizedDescription }
        return nil
    }

    private var allergenText: String {
        switch profile.ingredientAllergens.mode {
        case .notRecorded: return "Not recorded"
        case .noneKnown: return "No known allergens"
        case .specific:
            return profile.ingredientAllergens.ingredientIDs
                .map { normalizer?.ingredient(withID: $0)?.name ?? $0 }
                .joined(separator: ", ")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(profile.statusText)
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("profile-summary-status")
            summaryRow("Skin type", value: profile.skinType?.displayName ?? "Not provided", id: "skin-type")
            summaryRow("Concerns", value: profile.concernSummary, id: "concerns")
            Text("Ingredient allergens").font(.subheadline.weight(.semibold))
            if let ingredientLookupError {
                Text(ingredientLookupError)
                    .font(.caption)
                    .foregroundStyle(Color(hex: "#B3302C"))
                    .accessibilityIdentifier("ingredient-lookup-error")
            }
            Text(allergenText).accessibilityIdentifier("profile-summary-allergens")
        }
        .font(.subheadline)
        .foregroundStyle(Constants.semanticInkBrand)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func summaryRow(_ title: String, value: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).fontWeight(.semibold)
            Text(value).accessibilityIdentifier("profile-summary-\(id)")
        }
    }
}
