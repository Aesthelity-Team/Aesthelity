import Foundation
import Testing
@testable import Aesthelity

struct ExploreGuideTests {
    @Test func bundledGuidesHavePersistentUniqueIdentitiesAndContent() throws {
        let first = try ExploreGuideCatalog.load().guides
        let second = try ExploreGuideCatalog.load().guides
        #expect(first.count == 6)
        #expect(first == second)
        #expect(Set(first.map(\.id)).count == first.count)
        #expect(first.allSatisfy { !$0.title.isEmpty && !$0.category.isEmpty && !$0.summary.isEmpty })
    }

    @Test func searchMatchesGuideFieldsWithoutDependingOnCapitalizationOrPadding() throws {
        let guides = try ExploreGuideCatalog.load().guides
        let niacinamide = try #require(guides.first { $0.title == "Niacinamide guide" })
        for query in ["  NIACINAMIDE\n", niacinamide.category, niacinamide.summary, "ceramide production"] {
            #expect(ExploreGuideCatalog.search(guides, query: query).contains(niacinamide))
        }
        #expect(ExploreGuideCatalog.search(guides, query: " \n\t") == guides)
        #expect(ExploreGuideCatalog.search(guides, query: "no-such-topic-987").isEmpty)
    }

    @Test func malformedEmptyAndDuplicateGuideDataAreRejected() throws {
        #expect(throws: (any Error).self) { try ExploreGuideCatalog(data: Data("not JSON".utf8)) }
        #expect(throws: (any Error).self) { try ExploreGuideCatalog(data: Data("[]".utf8)) }
        let guide = try #require(ExploreGuideCatalog.load().guides.first)
        let duplicate = try JSONEncoder().encode([guide, guide])
        #expect(throws: (any Error).self) { try ExploreGuideCatalog(data: duplicate) }
        var incomplete = guide
        incomplete.title = " "
        #expect(throws: (any Error).self) {
            try ExploreGuideCatalog(data: JSONEncoder().encode([incomplete]))
        }
    }
    @Test func everyGuideOpensItsOwnCompleteArticleAndExactProducts() throws {
        let guides = try ExploreGuideCatalog.load().guides
        for guide in guides {
            let article = guide.articleDetail()
            #expect(article.id == guide.id)
            #expect(article.title == guide.title)
            #expect(article.introduction == guide.summary)
            #expect(article.fullContent == guide.fullContent)
            #expect(article.tips.map(\.id) == guide.keyTips.map(\.id))
            #expect(article.relatedProducts.map(\.id) == guide.relatedProductIDs)
            for product in article.relatedProducts {
                let detail = try #require(product.resolvedDetail())
                #expect(detail.id == product.id)
                #expect(detail.title == product.title)
            }
        }
    }

    @Test func spfInATitleDoesNotReplaceTheSelectedGuideWithAnExample() throws {
        let guide = GuideItem(title: "Different SPF guide", summary: "A distinct introduction",
                              fullContent: "The selected guide's full content.")
        #expect(guide.articleDetail().title == guide.title)
        #expect(guide.articleDetail().relatedProducts.isEmpty)
        #expect(guide.articleDetail().fullContent == guide.fullContent)
    }

    @Test func linksSurviveRenamingAndNeverResolveBySimilarTitles() throws {
        let database = ProductDatabase()
        let id = ProductDatabase.vitaminCID
        var original = try #require(database.product(for: id))
        let link = ArticleProductItem(id: id, title: original.title, subtitle: original.subtitle)
        original.title = "Renamed product"
        database.register(original)
        #expect(link.resolvedDetail(database: database)?.title == "Renamed product")

        let wrongID = UUID()
        let missing = ArticleProductItem(id: wrongID, title: original.title, subtitle: "")
        #expect(missing.resolvedDetail(database: database) == nil)
        let guide = GuideItem(title: "Missing link", relatedProductIDs: [wrongID])
        #expect(guide.articleDetail(database: database).relatedProducts.first?.title == "Product unavailable")
    }

    @Test func duplicateRelatedProductIDsAreRejected() throws {
        var guide = try #require(ExploreGuideCatalog.load().guides.first)
        let id = try #require(guide.relatedProductIDs.first)
        guide.relatedProductIDs = [id, id]
        #expect(throws: (any Error).self) {
            try ExploreGuideCatalog(data: JSONEncoder().encode([guide]))
        }
    }

    @MainActor @Test func guideScopeCountsOnlyMatchingGuidesAndWhitespaceResetsSearch() throws {
        let guides = try ExploreGuideCatalog.load().guides
        let view = ExploreView(searchText: "  NIACINAMIDE  ", selectedScope: .guides)
        #expect(view.filteredGuides == ExploreGuideCatalog.search(guides, query: "NIACINAMIDE"))
        #expect(view.totalResultsCount == view.filteredGuides.count)
        let blank = ExploreView(searchText: " \n\t", selectedScope: .guides)
        #expect(!blank.isSearching)
        #expect(blank.totalResultsCount == guides.count)
    }

}
