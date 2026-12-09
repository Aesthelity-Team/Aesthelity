import Foundation

public enum RoutineProductReference: Equatable, Hashable, Codable {
    case catalog(String)
    case manual(UUID)
}

/// Product information captured when a step is added; no safety conclusion is inferred.
public struct RoutineProductSnapshot: Equatable, Codable {
    public let reference: RoutineProductReference
    public let name: String
    public let brand: String?
    public let ingredientNames: [String]
    public let listStatus: String
    var normalizedIngredients: [NormalizedIngredient]
    let category: DemoProductCategory?
    let isFictional: Bool?

    init(_ product: DemoProduct) {
        category = product.category
        isFictional = product.isFictional
        reference = .catalog(product.id)
        name = product.name
        brand = product.brand
        ingredientNames = product.ingredients
        listStatus = product.ingredientListStatus.rawValue
        normalizedIngredients = []
    }

    init(detail product: ProductDetailItem) {
        reference = product.catalogId.map { .catalog($0) } ?? .manual(product.id)
        name = product.title
        brand = product.brand
        ingredientNames = product.ingredients
        listStatus = product.ingredientListStatus.rawValue
        normalizedIngredients = []
        category = DemoProductCategory(rawValue: product.category == .spf ? "sunscreen" : product.category.rawValue.lowercased())
        isFictional = nil
    }

    init(_ product: ManualProduct) {
        category = product.category
        isFictional = false
        reference = .manual(product.id)
        name = product.name
        brand = product.brand
        ingredientNames = product.ingredients.map(\.originalText)
        listStatus = product.listAttestedComplete
            ? IngredientListStatus.complete.rawValue
            : "User-entered; completeness not verified"
        normalizedIngredients = product.ingredients
    }

    private static let bundledFictionalIDs: Set<String> = {
        guard let catalog = try? DemoCatalog.load() else { return [] }
        return Set(catalog.products.filter(\.isFictional).map(\.id))
    }()

    var provenance: String {
        switch reference {
        case .catalog(let id):
            let fictional = isFictional ?? Self.bundledFictionalIDs.contains(id)
            return fictional ? "Fictional demo catalog" : "Catalog product"
        case .manual: return "Manually entered"
        }
    }

    var productID: UUID {
        switch reference {
        case .catalog(let id): return CatalogProductIdentity.uuid(forCatalogId: id)
        case .manual(let id): return id
        }
    }

    var step: RoutineStepItem {
        RoutineStepItem(stepNumber: 1, title: name, subtitle: brand ?? provenance, state: .incomplete, productId: productID, product: self)
    }
}

enum RoutineEditor {
    static let maximumSteps = 8

    static func draft(_ routine: RoutineRecord, name: String, period: RoutinePeriod, steps: [RoutineStepItem]) -> RoutineRecord {
        var result = routine
        result.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        result.period = period
        result.steps = numbered(steps)
        return result
    }

    static func validationErrors(name: String, steps: [RoutineStepItem]) -> [String] {
        var errors: [String] = []
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { errors.append("Enter a routine name.") }
        if steps.isEmpty { errors.append("Add at least one product before saving.") }
        if steps.count > maximumSteps { errors.append("Use at most \(maximumSteps) steps in a routine.") }
        return errors
    }

    static func numbered(_ steps: [RoutineStepItem]) -> [RoutineStepItem] {
        steps.enumerated().map { index, step in
            RoutineStepItem(id: step.id, stepNumber: index + 1, title: step.title,
                            subtitle: step.subtitle, state: step.state, hasClash: step.hasClash, productId: step.productId, product: step.product)
        }
    }

    static func adding(_ step: RoutineStepItem, to steps: [RoutineStepItem]) -> [RoutineStepItem] {
        guard steps.count < maximumSteps else { return steps }
        if let reference = step.product?.reference,
           steps.contains(where: { $0.product?.reference == reference }) { return steps }
        if let productID = step.productId,
           steps.contains(where: { $0.productId == productID }) { return steps }
        return numbered(steps + [step])
    }

    static func removing(_ id: UUID, from steps: [RoutineStepItem]) -> [RoutineStepItem] {
        numbered(steps.filter { $0.id != id })
    }

    static func moving(_ steps: [RoutineStepItem], from source: Int, to destination: Int) -> [RoutineStepItem] {
        guard steps.indices.contains(source), steps.indices.contains(destination) else { return steps }
        var result = steps
        result.insert(result.remove(at: source), at: destination)
        return numbered(result)
    }
}
