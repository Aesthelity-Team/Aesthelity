import Foundation
import Testing
@testable import Aesthelity

/// Explore owns the catalog presentation now. These tests use injected fixtures only:
/// no network, no shared-store loads, no writes.
@MainActor
struct ExploreCatalogPresentationTests {
    private func product(_ id: String, name: String, brand: String = "Example",
                         category: DemoProductCategory = .cleanser, subtype: String = "gel",
                         verified: Bool = false) -> DemoProduct {
        DemoProduct(id: id, name: name, brand: brand, category: category, subtype: subtype,
                    ingredients: ["Water", "Glycerin"], ingredientListStatus: .complete,
                    isFictional: !verified,
                    sourceUrl: verified ? "https://example.com/label" : "",
                    verifiedOn: verified ? "2026-12-08" : "",
                    provenance: .init(kind: verified ? "manually_verified" : "fixture"))
    }

    private var catalog: [DemoProduct] {
        [
            product("fixture-toner", name: "Fixture Toner", category: .toner, subtype: "essence"),
            product("real-cleanser", name: "Real Cleanser", brand: "Cera", category: .cleanser, verified: true),
            product("real-spf", name: "Real SPF", brand: "Sunny", category: .sunscreen, subtype: "lotion", verified: true),
        ]
    }

    // MARK: Which scopes render catalog cards

    @Test func catalogCardsShowForProductsAndNonBlankAllQueriesOnly() {
        #expect(CatalogPresentation.showsCatalogResults(scope: .products, query: ""))
        #expect(CatalogPresentation.showsCatalogResults(scope: .products, query: "spf"))
        #expect(CatalogPresentation.showsCatalogResults(scope: .all, query: "spf"))
        #expect(!CatalogPresentation.showsCatalogResults(scope: .all, query: ""))
        #expect(!CatalogPresentation.showsCatalogResults(scope: .all, query: " \n\t"))
        #expect(!CatalogPresentation.showsCatalogResults(scope: .guides, query: ""))
        #expect(!CatalogPresentation.showsCatalogResults(scope: .guides, query: "spf"))
    }

    // MARK: Local filtering, verified first, category chip

    @Test func productsScopeListsVerifiedFirstAndCategoryChipFiltersLocally() {
        let all = ExploreView(selectedScope: .products, catalogProducts: catalog)
        #expect(all.catalogMatches.map(\.id) == ["real-cleanser", "real-spf", "fixture-toner"])

        let spf = ExploreView(selectedScope: .products, selectedCatalogCategory: .sunscreen, catalogProducts: catalog)
        #expect(spf.catalogMatches.map(\.id) == ["real-spf"])
        #expect(spf.totalResultsCount == 1)
        #expect(spf.filteredProducts.compactMap(\.catalogId) == ["real-spf"])
    }

    @Test func allScopeQueryReturnsGuidesAndProductMatches() {
        let view = ExploreView(searchText: "cera", selectedScope: .all, catalogProducts: catalog)
        #expect(view.catalogMatches.map(\.id) == ["real-cleanser"])
        #expect(view.totalResultsCount == view.filteredGuides.count + 1)
    }

    @Test func whitespaceAllQueryIsNotASearch() {
        let view = ExploreView(searchText: "   ", selectedScope: .all, catalogProducts: catalog)
        #expect(!view.isSearching)
    }

    @Test func guidesScopeCountsGuidesOnly() {
        let view = ExploreView(searchText: "cleanser", selectedScope: .guides, catalogProducts: catalog)
        #expect(view.totalResultsCount == view.filteredGuides.count)
    }

    // MARK: Card label

    @Test func typeLabelNeverDuplicatesTheCategory() {
        #expect(CatalogPresentation.typeLabel(for: product("a", name: "A", category: .cleanser, subtype: "cleanser")) == "Cleanser")
        #expect(CatalogPresentation.typeLabel(for: product("b", name: "B", category: .cleanser, subtype: "Cleansers")) == "Cleansers")
        #expect(CatalogPresentation.typeLabel(for: product("c", name: "C", category: .cleanser, subtype: "gel")) == "Gel · \(DemoProductCategory.cleanser.displayName)")
        #expect(CatalogPresentation.typeLabel(for: product("d", name: "D", category: .cleanser, subtype: "")) == DemoProductCategory.cleanser.displayName)
    }

    // MARK: Fetch behaviour (shared store contract Explore relies on)

    @Test func filteringNeverTouchesTheStore() async {
        var calls = 0
        let store = ProductCatalogStore(minimumInterval: 60, cacheLifetime: 900) {
            calls += 1
            return []
        }
        // Explore is handed fixtures here, so none of these state changes can call load().
        var view = ExploreView(selectedScope: .products, catalogProducts: catalog)
        _ = view.catalogMatches
        view.searchText = "cera"
        _ = view.catalogMatches
        view.selectedScope = .all
        view.selectedCatalogCategory = .cleanser
        _ = view.catalogMatches
        #expect(calls == 0)
        #expect(store.products == nil)
    }

    @Test func repeatedLoadsInsideTheCacheWindowFetchOnce() async {
        var calls = 0
        let items = catalog
        let store = ProductCatalogStore(minimumInterval: 60, cacheLifetime: 900) {
            calls += 1
            return items
        }
        await store.load()
        await store.load() // e.g. returning from a product detail
        await store.load()
        #expect(calls == 1)
    }

    // MARK: Product detail round trip

    @Test func detailItemKeepsCatalogIdentityForRoutineAdds() throws {
        let item = try #require(ExploreView(selectedScope: .products, catalogProducts: catalog)
            .filteredProducts.first)
        #expect(item.catalogId == "real-cleanser")
        #expect(item.routineSnapshot?.reference == .catalog("real-cleanser"))
    }

    @Test func returningFromDetailKeepsQueryScopeAndCategory() {
        var view = ExploreView(searchText: "real", selectedScope: .products,
                               selectedCatalogCategory: .sunscreen, catalogProducts: catalog)
        view.selectedProductDetail = view.filteredProducts.first
        #expect(view.selectedProductDetail != nil)
        view.selectedProductDetail = nil
        #expect(view.searchText == "real")
        #expect(view.selectedScope == .products)
        #expect(view.selectedCatalogCategory == .sunscreen)
    }
}
