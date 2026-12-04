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
}
