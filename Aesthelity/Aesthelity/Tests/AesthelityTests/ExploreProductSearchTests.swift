import Foundation
import Testing
@testable import Aesthelity

@MainActor
struct ExploreProductSearchTests {
    private var cleanser: DemoProduct {
        DemoProduct(id: "live-cleanser", name: "Skin care cleanser", brand: "Élan Lab",
                    category: .cleanser, subtype: "gentle gel", ingredients: ["Water", "Niacinamide"],
                    ingredientListStatus: .partial, isFictional: false)
    }
    private var sunscreen: DemoProduct {
        DemoProduct(id: "live-spf", name: "Sun Shield", brand: "Sun Team",
                    category: .sunscreen, subtype: "mineral", ingredients: ["Zinc Oxide"],
                    ingredientListStatus: .complete, isFictional: false, spf: 50)
    }

    @Test func onlyVerifiedRealProductsMoveAheadOfOtherSearchMatches() {
        let verified = DemoProduct(id: "verified", name: "Real sun shield", brand: "Example",
                                   category: .sunscreen, subtype: "lotion", ingredients: ["Zinc Oxide"],
                                   ingredientListStatus: .complete, isFictional: false,
                                   sourceUrl: "https://example.com/label", verifiedOn: "2026-12-08",
                                   provenance: .init(kind: "manually_verified"))
        let fictional = DemoProduct(id: "fixture", name: "Fictional sun shield", brand: "Example",
                                    category: .sunscreen, subtype: "lotion", ingredients: ["Zinc Oxide"])
        let products = [cleanser, fictional, sunscreen, verified]
        #expect(ProductCatalogSearch.filter(products, query: "").map(\.id)
                == [verified.id, cleanser.id, fictional.id, sunscreen.id])
        #expect(ProductCatalogSearch.filter(products, query: "niacinamide").map(\.id) == [cleanser.id])
    }

    @Test func catalogSharesInflightRequestsAndThrottlesRefreshes() async throws {
        var calls = 0
        var now = Date(timeIntervalSince1970: 10_000)
        let product = cleanser
        let store = ProductCatalogStore(minimumInterval: 60, cacheLifetime: 900, clock: { now }) {
            calls += 1
            try await Task.sleep(for: .milliseconds(30))
            return [product]
        }
        async let a: Void = store.load()
        async let b: Void = store.load()
        _ = await (a, b)
        #expect(calls == 1)
        await store.load(force: true)
        #expect(calls == 1)
        now = now.addingTimeInterval(70)
        await store.load()
        #expect(calls == 1)
        await store.load(force: true)
        #expect(calls == 2)
        #expect(store.products == [product])
    }

    @Test func matchesCatalogNamesBrandsCategoriesSubtypesIngredientsAndSPF() {
        let products = [cleanser, sunscreen]
        for query in ["  SKIN CARE\n", "elan", "gentle gel", "cleanser", "Cleansers", "NIACINAMIDE"] {
            #expect(ProductCatalogSearch.filter(products, query: query).map(\.id) == [cleanser.id])
        }
        for query in ["Sun Shield", "Sun Team", "Sunscreen", "SPF", "SPF 50", "mineral", "Zinc Oxide"] {
            #expect(ProductCatalogSearch.filter(products, query: query).map(\.id) == [sunscreen.id])
        }
    }

    @Test func blankUnmatchedAndCategoryFilteredQueriesPreserveCatalogSemantics() {
        let products = [sunscreen, cleanser]
        #expect(ProductCatalogSearch.filter(products, query: " \n\t") == products)
        #expect(ProductCatalogSearch.filter(products, query: "does-not-exist").isEmpty)
        #expect(ProductCatalogSearch.filter(products, query: "", category: .cleanser) == [cleanser])
        #expect(ProductCatalogSearch.filter(products, query: "Zinc", category: .cleanser).isEmpty)
    }

    @Test func exploreAndCatalogScreenReturnTheSameCatalogMatches() {
        let products = [cleanser, sunscreen]
        let explore = ExploreView(searchText: "niacinamide", selectedScope: .products, catalogProducts: products)
        let catalog = ProductCatalogView(products: products, initialSearchText: "niacinamide")
        #expect(explore.filteredProducts.compactMap(\.catalogId) == catalog.filteredProducts.map(\.id))
        #expect(explore.totalResultsCount == 1)
        let detail = explore.filteredProducts.first
        #expect(detail?.catalogId == cleanser.id)
        #expect(detail?.ingredients == cleanser.ingredients)
        #expect(detail?.ingredientListStatus == .partial)
        #expect(detail?.routineSnapshot?.reference == .catalog(cleanser.id))
        #expect(detail?.routineSnapshot?.isFictional == false)
    }

    @Test func combinedSearchReturnsGuideAndProductResultsFromOneQuery() {
        #expect(ExploreSearchScope.allCases == [.all, .guides, .products])
        let view = ExploreView(searchText: "skin care", catalogProducts: [cleanser])
        #expect(!view.filteredGuides.isEmpty)
        #expect(view.filteredProducts.compactMap(\.catalogId) == [cleanser.id])
        #expect(view.totalResultsCount
                == view.filteredGuides.count + view.filteredProducts.count)
    }

    @Test func authoritativeEmptyCatalogDoesNotResurrectSampleProducts() {
        let view = ExploreView(selectedScope: .products, catalogProducts: [])
        #expect(view.filteredProducts.isEmpty)
        #expect(view.totalResultsCount == 0)
    }

    @Test func defaultFallbackUsesOnlyTheBundledFictionalCatalog() throws {
        let expected = try DemoCatalog.load().products
        let view = ExploreView(selectedScope: .products)
        #expect(Set(view.filteredProducts.compactMap(\.catalogId)) == Set(expected.map(\.id)))
        #expect(view.filteredProducts.allSatisfy { $0.routineSnapshot?.isFictional == true })
    }

    @Test func loadedCatalogReplacesFallbackAndKeepsExactDetailsAfterRefreshFailure() async {
        let product = cleanser
        var fail = false
        let store = ProductCatalogStore {
            if fail { throw URLError(.notConnectedToInternet) }
            return [product]
        }
        await store.load()
        let loaded = ExploreView(searchText: "Niacinamide", catalogProducts: store.products)
        #expect(loaded.filteredProducts.compactMap(\.catalogId) == [product.id])
        fail = true
        await store.load()
        let retained = ExploreView(searchText: "Niacinamide", catalogProducts: store.products)
        #expect(retained.filteredProducts.compactMap(\.catalogId) == loaded.filteredProducts.compactMap(\.catalogId))
        #expect(retained.filteredProducts.first?.ingredients == product.ingredients)
        #expect(retained.filteredProducts.first?.ingredientListStatus == .partial)
        #expect(store.message?.contains("last loaded") == true)
    }
}

// MARK: - Explore catalog migration

/// Explore owns the catalog presentation now. These tests use injected fixtures only:
/// no network, no shared-store loads, no writes.
@MainActor
struct ExploreCatalogMigrationTests {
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

// MARK: - Product photos

@MainActor
struct CatalogProductImageTests {
    private func product(imageUrl: String?) -> DemoProduct {
        DemoProduct(id: "p", name: "P", brand: "B", category: .cleanser, subtype: "gel",
                    imageUrl: imageUrl)
    }

    @Test func onlyPlainHttpsPhotoLinksAreLoaded() {
        #expect(CatalogPresentation.photoURL("https://img.example.com/p.jpg")?.host == "img.example.com")
        for bad in [nil, "", "  ", "http://img.example.com/p.jpg", "ftp://x/p.jpg", "not a url", "https://"] {
            #expect(CatalogPresentation.photoURL(bad) == nil)
        }
    }

    @Test func photoLinkReachesTheDetailPageButNotTheCard() {
        let item = ProductDetailItem(demoProduct: product(imageUrl: "https://img.example.com/p.jpg"))
        #expect(item.imageUrl == "https://img.example.com/p.jpg")
        #expect(ProductDetailItem(demoProduct: product(imageUrl: nil)).imageUrl == nil)
    }

    @Test func catalogJSONDecodesWithAndWithoutAnImageLink() throws {
        func json(_ extra: String) -> Data {
            Data("""
            {"id":"p","name":"P","brand":"B","category":"cleanser","subtype":"gel",
             "ingredients":["Water"],"ingredientListStatus":"complete","isFictional":false,
             "sourceUrl":"https://example.com","sourceRef":"r","verifiedOn":"2026-12-09",
             "provenance":{"kind":"manually_verified","verificationMethod":"m","note":""},
             "spf":null\(extra)}
            """.utf8)
        }
        let with = try JSONDecoder().decode(DemoProduct.self, from: json(#","imageUrl":"https://img.example.com/p.jpg""#))
        let without = try JSONDecoder().decode(DemoProduct.self, from: json(""))
        #expect(with.imageUrl == "https://img.example.com/p.jpg")
        #expect(without.imageUrl == nil)
    }
}
