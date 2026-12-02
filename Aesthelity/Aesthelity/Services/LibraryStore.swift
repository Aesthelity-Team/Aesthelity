import Combine
import Foundation

struct LibrarySnapshot: Codable {
    let productID: String
    let sourceType: String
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

    var detail: ProductDetailItem {
        var item = ProductDetailItem(
            id: UUID(uuidString: productID) ?? CatalogProductIdentity.uuid(forCatalogId: productID),
            title: name ?? "Saved product", subtitle: subtitle ?? "", brand: brand ?? "",
            category: category == "sunscreen" ? .spf : ProductCategory.allCases.first { $0.rawValue.lowercased() == category?.lowercased() } ?? .serum,
            isSaved: true, productDescription: productDescription, ingredients: ingredients ?? [],
            ingredientListStatus: ingredientListStatus ?? .unavailable, spf: spf, catalogId: catalogID)
        item.savedLibraryID = productID
        return item
    }
}

struct LibraryRecord: Decodable {
    let id: String
    let ownerUID: String
    let data: LibrarySnapshot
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
    @Published var message: String?
    private var sessionObservation: AnyCancellable?
    private var generation = UUID()
    private var loadRevision = UUID()

    private init() {
        sessionObservation = FirebaseAuthService.shared.$apiSessionRevision.sink { [weak self] _ in
            self?.generation = UUID()
            self?.records = []
            self?.message = nil
            self?.busy = false
        }
    }

    func contains(_ product: ProductDetailItem) -> Bool {
        records.contains { $0.id == product.libraryID || (product.catalogId != nil && $0.data.catalogID == product.catalogId) }
    }

    func reload() async {
        let version = generation
        let revision = UUID()
        loadRevision = revision
        do {
            let api = try AccountDataAPI.configured()
            let loaded = try await api.libraryRecords()
            guard version == generation, revision == loadRevision else { return }
            records = loaded
            message = nil
        } catch is CancellationError {} catch {
            guard version == generation, revision == loadRevision else { return }
            message = error.localizedDescription
        }
    }

    func toggle(_ product: ProductDetailItem) async {
        guard !busy else { return }
        let version = generation
        busy = true
        defer { if version == generation { busy = false } }
        do {
            let api = try AccountDataAPI.configured()
            if let saved = records.first(where: { $0.id == product.libraryID || (product.catalogId != nil && $0.data.catalogID == product.catalogId) }) {
                try await api.removeLibraryProduct(saved.id)
            } else {
                try await api.save(LibrarySnapshot(product), kind: "library", id: product.libraryID)
            }
            guard version == generation else { return }
            await reload()
        } catch is CancellationError {} catch {
            guard version == generation else { return }
            if error as? APIClientError == .alreadySaved { await reload() }
            else { message = error.localizedDescription }
        }
    }
}
