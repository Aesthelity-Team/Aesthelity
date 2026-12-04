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
    public var relatedProductTitles: [String]
    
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
        relatedProductTitles: [String] = []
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
        self.relatedProductTitles = relatedProductTitles
    }
}
