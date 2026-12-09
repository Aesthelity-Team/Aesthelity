import Combine
import Foundation

struct LibrarySnapshot: Codable {
    let productID: String?
    let sourceType: String?
    var catalogID: String?
    var name: String?
    var brand: String?
    var category: String?
    var subtitle: String?
    var ingredients: [String]?
    var ingredientListStatus: IngredientListStatus?
    var productDescription: String?
    var spf: Int?

    init(_ product: ProductDetailItem) {
        productID = product.libraryID
        sourceType = product.catalogId == nil ? "manual" : "catalog"
        catalogID = product.catalogId
        name = product.title
        brand = product.brand
        category = product.category == .spf ? "sunscreen" : product.category.rawValue.lowercased()
        subtitle = product.subtitle
        ingredients = product.ingredients
        ingredientListStatus = product.ingredientListStatus
        productDescription = product.productDescription
        spf = product.spf
    }

    func detail(id: String) -> ProductDetailItem {
        var item = ProductDetailItem(
            id: UUID(uuidString: id) ?? CatalogProductIdentity.uuid(forCatalogId: id),
            title: name ?? "Saved product", subtitle: subtitle ?? "", brand: brand ?? "",
            category: category == "sunscreen" ? .spf : ProductCategory.allCases.first { $0.rawValue.lowercased() == category?.lowercased() } ?? .serum,
            isSaved: true, productDescription: productDescription, ingredients: ingredients ?? [],
            ingredientListStatus: ingredientListStatus ?? .unavailable, spf: spf, catalogId: catalogID ?? (sourceType == "catalog" ? id : nil))
        item.savedLibraryID = id
        item.routineSnapshot = RoutineProductSnapshot(detail: item)
        return item
    }
}

struct LibraryRecord: Decodable {
    let id: String
    let ownerUID: String
    let data: LibrarySnapshot
    var detail: ProductDetailItem { data.detail(id: id) }
}
struct LibraryListResponse: Decodable {
    let contractVersion: Int
    let records: [LibraryRecord]
}
struct LibraryDeleteResponse: Decodable {
    let contractVersion: Int
    let saved: Bool
}

@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()
    @Published private(set) var records: [LibraryRecord] = []
    @Published private(set) var busy = false
    @Published private(set) var isLoading = false
    @Published private(set) var hasLoaded = false
    @Published var message: String?
    var canModify: Bool { hasLoaded && !isLoading && !busy }
    private let apiFactory: @MainActor () throws -> AccountDataAPI
    private var sessionObservation: AnyCancellable?
    private var generation = UUID()
    private var loadRevision = UUID()

    init(apiFactory: @escaping @MainActor () throws -> AccountDataAPI = { try AccountDataAPI.configured() }, observeSession: Bool = true) {
        self.apiFactory = apiFactory
        guard observeSession else { return }
        sessionObservation = FirebaseAuthService.shared.$apiSessionRevision.sink { [weak self] _ in
            self?.generation = UUID()
            self?.records = []
            self?.message = nil
            self?.busy = false
            self?.isLoading = false
            self?.hasLoaded = false
        }
    }

    func contains(_ product: ProductDetailItem) -> Bool {
        records.contains { $0.id == product.libraryID || (product.catalogId != nil && $0.data.catalogID == product.catalogId) }
    }

    func reload() async {
        #if DEBUG
        // Explicit saved-Library fixtures for offline routine UI journeys, never the full catalog.
        if ProcessInfo.processInfo.arguments.contains("--rt02-ui-testing"),
           ProcessInfo.processInfo.arguments.contains("--rt02-library-fixtures"),
           let catalog = try? DemoCatalog.load() {
            let savedIDs: Set<String> = ["cleanser_gel", "cleanser_oil", "serum_retinol", "treatment_exfoliant", "mask_partial"]
            records = catalog.products.filter { savedIDs.contains($0.id) }.map {
                LibraryRecord(id: $0.id, ownerUID: "ui-fixture", data: LibrarySnapshot(ProductDetailItem(demoProduct: $0)))
            }
            hasLoaded = true
            message = nil
            return
        }
        #endif
        let version = generation
        let revision = UUID()
        loadRevision = revision
        isLoading = true
        hasLoaded = false
        defer { if version == generation, revision == loadRevision { isLoading = false } }
        do {
            let api = try apiFactory()
            let loaded = try await api.libraryRecords()
            guard version == generation, revision == loadRevision else { return }
            records = loaded
            hasLoaded = true
            message = nil
            // Reuse this response: no extra fetches, and only persist routines that changed.
            try RoutineStore.shared.restoreMissingIngredientSnapshots(from: loaded.map(\.detail))
        } catch is CancellationError {} catch {
            guard version == generation, revision == loadRevision else { return }
            message = error.localizedDescription
        }
    }

    func replaceSaved(_ product: ProductDetailItem) async {
        guard canModify, contains(product) else { return }
        let version = generation
        busy = true
        defer { if version == generation { busy = false } }
        do {
            let api = try apiFactory()
            let id = records.first { $0.id == product.libraryID }?.id ?? product.libraryID
            try await api.save(LibrarySnapshot(product), kind: "library", id: id)
            guard version == generation else { return }
            await reload()
        } catch {
            guard version == generation else { return }
            message = "Saved on this device, but the library copy could not be updated. Please retry updating the saved copy."
        }
    }

    func toggle(_ product: ProductDetailItem) async {
        guard canModify else { return }
        let version = generation
        busy = true
        defer { if version == generation { busy = false } }
        do {
            let api = try apiFactory()
            if let saved = records.first(where: { $0.id == product.libraryID || (product.catalogId != nil && $0.data.catalogID == product.catalogId) }) {
                try await api.removeLibraryProduct(saved.id)
            } else {
                try await api.save(LibrarySnapshot(product), kind: "library", id: product.libraryID)
            }
            guard version == generation else { return }
            await reload()
        } catch is CancellationError {} catch {
            guard version == generation else { return }
            hasLoaded = false
            if error as? APIClientError == .alreadySaved { await reload() }
            else { message = error.localizedDescription }
        }
    }
}
