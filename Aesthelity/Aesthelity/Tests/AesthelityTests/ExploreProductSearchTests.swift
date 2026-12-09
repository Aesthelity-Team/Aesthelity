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
