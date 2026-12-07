import Foundation

/// Validated AAD title/link catalogs and local search. The bundled catalog works offline.
struct ExploreGuideCatalog {
    let guides: [GuideItem]

    enum CatalogError: Error {
        case missingResource
        case invalidContent
    }

    init(data: Data) throws {
        let decoded = try JSONDecoder().decode([GuideItem].self, from: data)
        guard !decoded.isEmpty, decoded.count <= 100,
              Set(decoded.map(\.id)).count == decoded.count,
              Set(decoded.compactMap(\.articleURL)).count == decoded.count,
              decoded.allSatisfy({ guide in
                  guard let url = guide.articleURL else { return false }
                  return AADArticleImporter.articleURL(url.absoluteString) == url
                    && guide.id == AADArticleImporter.article(title: guide.title, url: url).id
                    && !guide.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && guide.title.count <= 240
                    && guide.source == AADArticleImporter.publisher
                    && guide.category == AADArticleImporter.category
                    && guide.summary.isEmpty && guide.fullContent.isEmpty
                    && guide.keyTips.isEmpty && guide.relatedProductIDs.isEmpty
              }) else { throw CatalogError.invalidContent }
        guides = AADArticleImporter.applicableArticles(decoded)
    }

    static func load(bundle: Bundle = .main) throws -> ExploreGuideCatalog {
        guard let url = bundle.url(forResource: "ExploreGuides", withExtension: "json") else {
            throw CatalogError.missingResource
        }
        return try ExploreGuideCatalog(data: Data(contentsOf: url))
    }

    static func search(_ guides: [GuideItem], query: String) -> [GuideItem] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return guides }
        return guides.filter { guide in
            let fields = [guide.title, guide.source, guide.category, guide.summary,
                          guide.tag, guide.fullContent]
                + guide.keyTips.flatMap { [$0.title, $0.subtitle] }
            return fields.contains { $0.localizedStandardContains(query) }
        }
    }
}
