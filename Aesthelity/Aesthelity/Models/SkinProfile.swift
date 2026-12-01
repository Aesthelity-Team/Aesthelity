import Foundation

/// Information the user chooses to provide. Ingredient avoidance is a preference,
/// not a diagnosed allergy. Allergies are recorded separately in `ingredientAllergens`,
/// chosen from catalog ingredients, and only that field feeds analysis.
struct SkinProfile: Codable, Equatable {
    enum SetupStatus: String, Codable {
        case notStarted = "not-started"
        case skipped
        /// Setup was submitted; optional fields and unresolved ingredients may remain.
        case completed
    }

    enum SkinType: String, CaseIterable, Codable {
        case normal
        case dry
        case oily
        case combination
    }

    /// Stable identifiers corresponding to the existing onboarding concern choices.
    enum Concern: String, CaseIterable, Codable {
        case acneProne = "acne-prone"
        case sensitivityAndRedness = "sensitivity-and-redness"
        case barrierRepair = "barrier-repair"
        case fineLines = "fine-lines"
        case drynessAndHydration = "dryness-and-hydration"
        case darkSpots = "dark-spots"
        case oilControlAndPores = "oil-control-and-pores"
        case unevenTexture = "uneven-texture"
    }

    var schemaVersion: Int
    var skinType: SkinType?
    var concerns: Set<Concern>
    /// Keeps original text, matching status, and warnings from DATA-02 intact.
    var avoidedIngredients: [NormalizedIngredient]
    /// The person's own answer about allergens. Older saved profiles decode as not recorded.
    var ingredientAllergens: RecordedAllergens
    var setupStatus: SetupStatus

    init(
        skinType: SkinType? = nil,
        concerns: Set<Concern> = [],
        avoidedIngredients: [NormalizedIngredient] = [],
        ingredientAllergens: RecordedAllergens = .notRecorded,
        setupStatus: SetupStatus = .notStarted,
        schemaVersion: Int = 1
    ) {
        self.schemaVersion = schemaVersion
        self.skinType = skinType
        self.concerns = concerns
        self.avoidedIngredients = avoidedIngredients
        self.ingredientAllergens = ingredientAllergens
        self.setupStatus = setupStatus
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, skinType, concerns, avoidedIngredients, ingredientAllergens, setupStatus
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if decoder.userInfo[.protectedAPI] as? Bool == true {
            let required: [CodingKeys] = [.schemaVersion, .concerns, .avoidedIngredients, .setupStatus]
            for key in required {
                guard container.contains(key), try !container.decodeNil(forKey: key) else {
                    throw DecodingError.keyNotFound(key, .init(codingPath: decoder.codingPath,
                                                             debugDescription: "Incomplete account record"))
                }
            }
        }

        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        skinType = try container.decodeIfPresent(SkinType.self, forKey: .skinType)
        concerns = try container.decode(Set<Concern>.self, forKey: .concerns)
        avoidedIngredients = try container.decode([NormalizedIngredient].self, forKey: .avoidedIngredients)
        // Optional on purpose: records saved before this field existed mean "not recorded".
        ingredientAllergens = try container.decodeIfPresent(RecordedAllergens.self, forKey: .ingredientAllergens) ?? .notRecorded
        setupStatus = try container.decode(SetupStatus.self, forKey: .setupStatus)
    }

    var isComplete: Bool { setupStatus == .completed }

    /// A fresh skipped profile does not accidentally submit an unfinished draft.
    static var skipped: SkinProfile { SkinProfile(setupStatus: .skipped) }
}

extension SkinProfile.SkinType {
    var title: String {
        switch self {
        case .normal: "Normal"
        case .dry: "Dry"
        case .oily: "Oily"
        case .combination: "Combination"
        }
    }
}

extension SkinProfile.Concern {
    /// The same words as the onboarding choices, so the profile reads back what the user picked.
    var title: String {
        switch self {
        case .acneProne: "Acne prone"
        case .sensitivityAndRedness: "Sensitivity & redness"
        case .barrierRepair: "Barrier repair"
        case .fineLines: "Anti-aging / fine lines"
        case .drynessAndHydration: "Dryness & hydration"
        case .darkSpots: "Hyperpigmentation & dark spots"
        case .oilControlAndPores: "Oil control & pores"
        case .unevenTexture: "Uneven texture"
        }
    }
}

extension SkinProfile {
    /// Concerns in onboarding order. `concerns` itself is an unordered set.
    var orderedConcerns: [Concern] { Concern.allCases.filter(concerns.contains) }

    var skinTypeSummary: String {
        summary(skinType.map { "\($0.title) skin" } ?? "Skin type not selected")
    }

    var concernsSummary: String {
        let titles = orderedConcerns.map(\.title)
        return summary(titles.isEmpty ? "None selected" : titles.joined(separator: ", "))
    }

    var avoidedIngredientsSummary: String {
        let names = avoidedIngredients.map(\.originalText)
        return isComplete ? (names.isEmpty ? "None" : names.joined(separator: ", ")) : "None"
    }

    private func summary(_ completed: String) -> String {
        switch setupStatus {
        case .notStarted: "Not set up"
        case .skipped: "Skipped"
        case .completed: completed
        }
    }
}

/// A person's recorded answer about ingredient allergens.
/// Nothing is assumed: anything unclear stays `notRecorded`, which analysis treats as
/// incomplete and never as an empty allergy list.
struct RecordedAllergens: Codable, Equatable {
    enum Mode: String, Codable {
        case notRecorded = "unknown"
        case noneKnown = "none"
        case specific
    }

    let mode: Mode
    /// Canonical catalog ingredient IDs. Empty unless `mode` is `.specific`.
    let ingredientIDs: [String]

    static let notRecorded = RecordedAllergens(mode: .notRecorded, ingredientIDs: [])

    init(mode: Mode, ingredientIDs: [String]) {
        switch mode {
        case .specific:
            let ids = Array(Set(ingredientIDs)).sorted()
            // Choosing "specific" without picking anything says nothing yet.
            self.mode = ids.isEmpty ? .notRecorded : .specific
            self.ingredientIDs = ids
        case .noneKnown:
            self.mode = .noneKnown
            self.ingredientIDs = []
        case .notRecorded:
            self.mode = .notRecorded
            self.ingredientIDs = []
        }
    }

    private enum CodingKeys: String, CodingKey { case mode, ingredientIDs }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try container.decodeIfPresent(String.self, forKey: .mode) ?? Mode.notRecorded.rawValue
        let ids = try container.decodeIfPresent([String].self, forKey: .ingredientIDs) ?? []
        // An unrecognized mode from a newer or damaged record is never read as "no allergies".
        self.init(mode: Mode(rawValue: raw) ?? .notRecorded, ingredientIDs: ids)
    }

    /// The request payload analysis sends for this answer.
    var analysisPayload: RecordedAllergiesPayload {
        AllergyRecording.payload(mode: mode.rawValue, ingredientIDs: ingredientIDs)
    }
}
