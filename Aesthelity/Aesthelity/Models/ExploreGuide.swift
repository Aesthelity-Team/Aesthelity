import Foundation

public struct GuideTip: Identifiable, Equatable, Codable {
    public let id: UUID
    public let title: String
    public let subtitle: String
    
    public init(id: UUID = UUID(), title: String, subtitle: String) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
    }
}

public struct GuideItem: Identifiable, Equatable, Codable {
    public let id: UUID
    public var title: String
    public var readTime: String
    public var source: String
    public var category: String
    public var tag: String
    public var summary: String
    public var fullContent: String
    public var keyTips: [GuideTip]
    public var relatedProductIDs: [UUID]
    public var articleURL: URL?
    
    public init(
        id: UUID = UUID(),
        title: String,
        readTime: String = "3 min read",
        source: String = "Skin Intelligence",
        category: String = "Sun Protection",
        tag: String = "GUIDE",
        summary: String = "",
        fullContent: String = "",
        keyTips: [GuideTip] = [],
        relatedProductIDs: [UUID] = [],
        articleURL: URL? = nil
    ) {
        self.id = id
        self.title = title
        self.readTime = readTime
        self.source = source
        self.category = category
        self.tag = tag
        self.summary = summary
        self.fullContent = fullContent
        self.keyTips = keyTips
        self.relatedProductIDs = relatedProductIDs
        self.articleURL = articleURL
    }
}

extension GuideItem {
    /// Preserve the selected guide's identity and content, including guides whose title contains SPF.
    func articleDetail(database: ProductDatabase = .shared) -> ArticleDetailItem {
        ArticleDetailItem(
            id: id, badge: tag, title: title,
            metadata: "\(source) · \(readTime)", introduction: summary,
            fullContent: fullContent,
            tips: keyTips.map { ArticleTipItem(id: $0.id, title: $0.title, subtitle: $0.subtitle) },
            relatedProducts: relatedProductIDs.map { id in
                let product = database.product(for: id)
                return ArticleProductItem(id: id, title: product?.title ?? "Product unavailable",
                                          subtitle: product?.subtitle ?? "This product is no longer available.")
            }
        )
    }
}
