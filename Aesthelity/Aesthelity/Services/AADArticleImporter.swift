import CryptoKit
import Foundation
import SwiftSoup

/// Imports only title links from AAD's Basic skin care listing. No article bodies, images,
/// page scripts, backend credentials, or app-user data are involved.
struct AADArticleImporter {
    static let listingURL = URL(string: "https://www.aad.org/public/everyday-care/skin-care-basics/care")!
    static let publisher = "American Academy of Dermatology"
    static let category = "Basic skin care"
    static let maximumBytes = 2 * 1_024 * 1_024


    // Exact replacements for the listing's three baby/child-focused entries.
    private static let replacements: [(title: String, path: String)] = [
        ("Dermatologists' top tips for relieving dry skin",
         "/public/everyday-care/skin-care-basics/dry/dermatologists-tips-relieve-dry-skin"),
        ("How to control oily skin", "/public/everyday-care/skin-care-basics/dry/oily-skin"),
        ("How to pick the right moisturizer for your skin",
         "/public/everyday-care/skin-care-basics/dry/pick-moisturizer")
    ]

    static func isChildFocused(_ guide: GuideItem) -> Bool {
        let text = guide.title + " " + (guide.articleURL?.lastPathComponent.replacingOccurrences(of: "-", with: " ") ?? "")
        return text.range(of: #"\b(baby|babies|newborns?|infants?|toddlers?|child|children|kids?)\b"#,
                          options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Apply to imports and caches, preserving every unaffected article's order and identity.
    static func applicableArticles(_ guides: [GuideItem]) -> [GuideItem] {
        var seen = Set(guides.filter { !isChildFocused($0) }.compactMap(\.articleURL))
        var remaining = replacements.makeIterator()
        return guides.compactMap { guide in
            guard isChildFocused(guide) else { return guide }
            while let replacement = remaining.next() {
                let url = URL(string: "https://www.aad.org" + replacement.path)!
                if seen.insert(url).inserted { return article(title: replacement.title, url: url) }
            }
            return nil
        }
    }

    enum ImportError: Error {
        case invalidResponse
        case invalidPage
        case tooLarge
        case noArticles
    }

    /// Accept direct articles below the selected listing and the three explicit replacement URLs.
    /// Tracking queries and fragments do not change the article's identity.
    static func articleURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw, relativeTo: listingURL)?.absoluteURL,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "www.aad.org",
              components.user == nil, components.password == nil, components.port == nil else { return nil }
        let prefix = listingURL.path + "/"
        if !replacements.contains(where: { $0.path == components.path }) {
            guard components.path.hasPrefix(prefix) else { return nil }
            let slug = String(components.path.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
            guard !slug.isEmpty, slug.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
            components.path = prefix + slug
        }
        components.scheme = "https"
        components.host = "www.aad.org"
        components.query = nil
        components.fragment = nil
        return components.url
    }

    static func article(title: String, url: URL) -> GuideItem {
        // Stable across refreshes, launches, and title edits. Do not use Swift's randomized hashValue.
        let hex = SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(16)
            .map { String(format: "%02x", $0) }.joined()
        let segments = [8, 4, 4, 4, 12]
        var offset = hex.startIndex
        let uuid = segments.map { count -> String in
            let end = hex.index(offset, offsetBy: count)
            defer { offset = end }
            return String(hex[offset..<end])
        }.joined(separator: "-")
        return GuideItem(id: UUID(uuidString: uuid)!, title: title, readTime: "",
                         source: publisher, category: category, tag: "AAD ARTICLE", articleURL: url)
    }

    static func parse(_ data: Data) throws -> [GuideItem] {
        guard data.count <= maximumBytes else { throw ImportError.tooLarge }
        guard let html = String(data: data, encoding: .utf8) else { throw ImportError.invalidPage }
        let document = try SwiftSoup.parse(html)
        // Excludes navigation, advertising, image-only anchors, and footer links.
        let links = try document.select("main .card-deck a.card-title[href]")
        var articles: [GuideItem] = []
        var seen = Set<URL>()
        for link in links {
            let title = try link.text().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            guard !title.isEmpty, title.count <= 240,
                  let url = articleURL(try link.attr("href")), seen.insert(url).inserted else { continue }
            articles.append(article(title: title, url: url))
            guard articles.count <= 100 else { throw ImportError.invalidPage }
        }
        guard !articles.isEmpty else { throw ImportError.noArticles }
        return applicableArticles(articles)
    }

    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let transport: Transport

    init(transport: @escaping Transport = { try await AADArticleImporter.download($0) }) {
        self.transport = transport
    }

    func fetch() async throws -> [GuideItem] {
        var request = URLRequest(url: Self.listingURL, timeoutInterval: 20)
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        let (data, response) = try await transport(request)
        try Self.validate(response)
        try Task.checkCancellation()
        return try Self.parse(data)
    }

    private static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              response.url?.host?.lowercased() == Self.listingURL.host,
              response.url?.scheme == "https",
              response.url?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                == Self.listingURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
              response.mimeType?.lowercased() == "text/html" else { throw ImportError.invalidResponse }
        guard response.expectedContentLength <= Self.maximumBytes else { throw ImportError.tooLarge }
    }

    private static func download(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 25
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        try Self.validate(response)
        var data = Data()
        for try await byte in bytes {
            guard data.count < Self.maximumBytes else { throw ImportError.tooLarge }
            data.append(byte)
        }
        try Task.checkCancellation()
        return (data, response)
    }
}
