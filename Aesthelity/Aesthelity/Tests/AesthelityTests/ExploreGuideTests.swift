import Foundation
import Testing
@testable import Aesthelity

struct ExploreGuideTests {
    // Mirrors the public listing's main/card-deck/card-title structure, without its article bodies.
    static let listing = """
    <html><body>
      <nav><a class="card-title" href="/public/everyday-care/skin-care-basics/care/navigation">Navigation</a></nav>
      <main><div class="card-deck">
        <a href="/public/everyday-care/skin-care-basics/care/cleanse"><img src="ignored.jpg"></a>
        <div class="card-body">
          <a class="card-title card-title-lg" href="/public/everyday-care/skin-care-basics/care/cleanse?utm_source=test#tips">
            Cleanse &amp; <span>care</span>
          </a><p class="card-text">Do not import this description.</p>
        </div>
        <a class="card-title" href="https://www.aad.org/public/everyday-care/skin-care-basics/care/cleanse/">Duplicate</a>
        <a class="card-title" href="//www.aad.org/public/everyday-care/skin-care-basics/care/another">Another article</a>
        <a class="card-title" href="https://example.com/advert">Advertisement</a>
        <a class="card-title" href="javascript:alert(1)">Bad link</a>
        <a class="card-title" href="/public/everyday-care/skin-care-basics/care/empty"> </a>
      </div></main>
      <footer><a class="card-title" href="/public/everyday-care/skin-care-basics/care/footer">Footer</a></footer>
    </body></html>
    """

    @Test func bundledAADCardsContainOnlyValidTitlesAndOriginalArticleLinks() throws {
        let first = try ExploreGuideCatalog.load().guides
        #expect(first.count == 12)
        #expect(first == (try ExploreGuideCatalog.load().guides))
        for guide in first {
            let url = try #require(guide.articleURL)
            #expect(AADArticleImporter.articleURL(url.absoluteString) == url)
            #expect(guide.id == AADArticleImporter.article(title: guide.title, url: url).id)
            #expect(guide.source == AADArticleImporter.publisher)
            #expect(guide.fullContent.isEmpty && guide.summary.isEmpty && guide.keyTips.isEmpty)
            #expect(guide.relatedProductIDs.isEmpty)
        }
    }

    @Test func extractsOnlyMainTitleAnchorsAndCanonicalizesDuplicates() throws {
        let guides = try AADArticleImporter.parse(Data(Self.listing.utf8))
        #expect(guides.map(\.title) == ["Cleanse & care", "Another article"])
        #expect(guides[0].articleURL?.absoluteString
                == AADArticleImporter.listingURL.absoluteString + "/cleanse")
        #expect(guides.allSatisfy { $0.summary.isEmpty && $0.fullContent.isEmpty })
        #expect(try ExploreGuideCatalog(data: JSONEncoder().encode(guides)).guides == guides)
    }

    @Test func articleIdentitySurvivesTitleChangesAndTrackingParameters() throws {
        let original = try #require(AADArticleImporter.parse(Data(Self.listing.utf8)).first)
        let url = try #require(AADArticleImporter.articleURL(original.articleURL!.absoluteString + "?tracking=1"))
        #expect(original.id == AADArticleImporter.article(title: "Updated headline", url: url).id)
    }

    @Test func refusesUnrelatedUnsafeAndNonArticleURLs() {
        for raw in ["https://aad.org.evil.test/public/everyday-care/skin-care-basics/care/test",
                    "http://www.aad.org/public/everyday-care/skin-care-basics/care/test",
                    "https://user:password@www.aad.org/public/everyday-care/skin-care-basics/care/test",
                    "https://www.aad.org:8443/public/everyday-care/skin-care-basics/care/test",
                    "/public/everyday-care/skin-care-basics/care",
                    "/public/everyday-care/skin-care-basics/care/nested/article",
                    "/public/everyday-care/skin-care-basics/care/test%2felsewhere",
                    "/public/everyday-care/skin-care-basics/care/../outside", "javascript:alert(1)"] {
            #expect(AADArticleImporter.articleURL(raw) == nil, "\(raw)")
        }
    }

    @Test func rejectsChangedMarkupOversizedAndInvalidCatalogsWithoutFakeGuides() throws {
        #expect(throws: (any Error).self) { try AADArticleImporter.parse(Data("<main>No title cards</main>".utf8)) }
        #expect(throws: (any Error).self) {
            try AADArticleImporter.parse(Data(repeating: 32, count: AADArticleImporter.maximumBytes + 1))
        }
        #expect(throws: (any Error).self) { try ExploreGuideCatalog(data: Data("[]".utf8)) }
        let guide = try #require(ExploreGuideCatalog.load().guides.first)
        #expect(throws: (any Error).self) {
            try ExploreGuideCatalog(data: JSONEncoder().encode([guide, guide]))
        }
        var invalid = guide
        invalid.articleURL = URL(string: "https://example.com/wrong")
        #expect(throws: (any Error).self) {
            try ExploreGuideCatalog(data: JSONEncoder().encode([invalid]))
        }
    }

    @Test func localSearchMatchesTitlesCategoriesAndPublisherAndHandlesEmptyQueries() throws {
        let guides = try ExploreGuideCatalog.load().guides
        let face = try #require(guides.first { $0.title == "Face washing 101" })
        #expect(ExploreGuideCatalog.search(guides, query: "  FACE WASHING\n") == [face])
        #expect(ExploreGuideCatalog.search(guides, query: "Basic skin care") == guides)
        #expect(ExploreGuideCatalog.search(guides, query: "American Academy") == guides)
        #expect(ExploreGuideCatalog.search(guides, query: " \n\t") == guides)
        #expect(ExploreGuideCatalog.search(guides, query: "no-such-topic-987").isEmpty)
    }

    @Test func fetchChecksResponseBeforeParsing() async throws {
        for (status, mime, url) in [
            (503, "text/html", AADArticleImporter.listingURL),
            (200, "application/json", AADArticleImporter.listingURL),
            (200, "text/html", URL(string: "https://example.com/redirect")!)
        ] {
            let importer = AADArticleImporter { request in
                #expect(request.url == AADArticleImporter.listingURL)
                return (Data(Self.listing.utf8),
                        HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                        headerFields: ["Content-Type": mime])!)
            }
            await #expect(throws: (any Error).self) { try await importer.fetch() }
        }
        let importer = AADArticleImporter { _ in
            (Data(Self.listing.utf8),
             HTTPURLResponse(url: AADArticleImporter.listingURL, statusCode: 200, httpVersion: nil,
                             headerFields: ["Content-Type": "text/html; charset=utf-8"])!)
        }
        #expect(try await importer.fetch().count == 2)
    }

    @Test func babyAndChildArticlesAreReplacedInFreshImportsAndCachedCatalogs() throws {
        let childTitles = [
            ("How to bathe your newborn", "newborn-bath"),
            ("How to care for your baby's skin", "baby-skin"),
            ("How often do children need a bath?", "children-baths")
        ]
        let links = childTitles.map { title, slug in
            "<a class='card-title' href='\(AADArticleImporter.listingURL.absoluteString)/\(slug)'>\(title)</a>"
        }.joined()
        let html = Self.listing.replacingOccurrences(of: "</div></main>", with: links + "</div></main>")
        let parsed = try AADArticleImporter.parse(Data(html.utf8))
        #expect(parsed.prefix(2).map(\.title) == ["Cleanse & care", "Another article"])
        #expect(!parsed.contains(where: AADArticleImporter.isChildFocused))
        #expect(parsed.suffix(3).map(\.title) == [
            "Dermatologists' top tips for relieving dry skin",
            "How to control oily skin",
            "How to pick the right moisturizer for your skin"
        ])
        let oldCachedGuides = childTitles.map { title, slug in
            AADArticleImporter.article(title: title,
                url: URL(string: AADArticleImporter.listingURL.absoluteString + "/" + slug)!)
        }
        let decoded = try ExploreGuideCatalog(data: JSONEncoder().encode(oldCachedGuides)).guides
        #expect(decoded == Array(parsed.suffix(3)))
        #expect(AADArticleImporter.applicableArticles(decoded) == decoded)
    }

    @Test func replacementsUseExactVerifiedURLsWithoutExpandingTheAllowedSection() throws {
        let bundled = try ExploreGuideCatalog.load().guides
        #expect(!bundled.contains(where: AADArticleImporter.isChildFocused))
        #expect(bundled.count == 12)
        #expect(bundled.filter { $0.articleURL?.path.contains("/dry/") == true }.count == 3)
        #expect(AADArticleImporter.articleURL(
            "https://www.aad.org/public/everyday-care/skin-care-basics/dry/unselected-article") == nil)
        for guide in bundled {
            #expect(AADArticleImporter.articleURL(try #require(guide.articleURL).absoluteString) == guide.articleURL)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["AAD_LIVE_IMPORT"] == "1"))
    func liveAADListingImportsOnTheDevice() async throws {
        let guides = try await AADArticleImporter().fetch()
        #expect(guides.contains { $0.title == "Face washing 101" })
        #expect(try ExploreGuideCatalog(data: JSONEncoder().encode(guides)).guides == guides)
    }
}
