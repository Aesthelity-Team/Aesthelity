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
            .accessibilityIdentifier("allergen-mode")
            if mode == .specific {
                DisclosureGroup("Choose ingredients (\(ingredientIDs.count) selected)") {
                    ForEach(choices) { ingredient in
                        Toggle(ingredient.name, isOn: Binding(
                            get: { ingredientIDs.contains(ingredient.id) },
                            set: { isOn in
                                if isOn { ingredientIDs.insert(ingredient.id) } else { ingredientIDs.remove(ingredient.id) }
                            }
                        ))
                        .accessibilityIdentifier("allergen-\(ingredient.id)")
                    }
                }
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
                    .foregroundStyle(.red)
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
