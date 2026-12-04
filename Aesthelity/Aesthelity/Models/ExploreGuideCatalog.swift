import Foundation

/// Bundled guide content and local search. No network connection is required.
struct ExploreGuideCatalog {
    let guides: [GuideItem]

    enum CatalogError: Error {
        case missingResource
        case invalidContent
    }

    init(data: Data) throws {
        let decoded = try JSONDecoder().decode([GuideItem].self, from: data)
        guard !decoded.isEmpty,
              Set(decoded.map(\.id)).count == decoded.count,
              decoded.allSatisfy({ guide in
                  [guide.title, guide.category, guide.summary, guide.fullContent].allSatisfy {
                      !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                  } && Set(guide.keyTips.map(\.id)).count == guide.keyTips.count
                    && Set(guide.relatedProductIDs).count == guide.relatedProductIDs.count
              }) else { throw CatalogError.invalidContent }
        guides = decoded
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
