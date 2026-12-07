import Combine
import Foundation

/// Public article metadata is cached on this phone, independently of accounts and backend data.
@MainActor
final class ExploreGuideStore: ObservableObject {
    @Published private(set) var guides: [GuideItem]
    @Published private(set) var isLoading = false
    @Published private(set) var message: String?
    private(set) var lastUpdated: Date?

    private let cacheURL: URL?
    private let fetch: () async throws -> [GuideItem]
    private let now: () -> Date
    private var lastAttempt: Date?

    private struct Cache: Codable {
        let schemaVersion: Int
        let fetchedAt: Date
        let guides: [GuideItem]
    }

    nonisolated static var defaultCacheURL: URL {
        URL.cachesDirectory.appendingPathComponent("ExploreAAD/articles-v1.json")
    }

    init(cacheURL: URL? = ExploreGuideStore.defaultCacheURL,
         bundled: [GuideItem]? = nil,
         now: @escaping () -> Date = Date.init,
         fetch: @escaping () async throws -> [GuideItem] = { try await AADArticleImporter().fetch() }) {
        self.cacheURL = cacheURL
        self.fetch = fetch
        self.now = now
        guides = bundled ?? ((try? ExploreGuideCatalog.load().guides) ?? [])
        if let cacheURL, let data = try? Data(contentsOf: cacheURL), data.count <= 512 * 1_024,
           let cache = try? JSONDecoder().decode(Cache.self, from: data),
           cache.schemaVersion == 1, cache.fetchedAt <= now(),
           let validated = try? Self.validated(cache.guides) {
            guides = validated
            lastUpdated = cache.fetchedAt
        }
        if guides.isEmpty { message = "Article links are unavailable. Try refreshing AAD." }
    }

    /// Refresh once per day, or explicitly with pull-to-refresh/Retry.
    /// A failed automatic request is cooled down for one minute to avoid tab-switch request loops.
    func refresh(force: Bool = false) async {
        guard !isLoading else { return }
        let date = now()
        if !force {
            if let lastUpdated, date.timeIntervalSince(lastUpdated) >= 0,
               date.timeIntervalSince(lastUpdated) < 24 * 60 * 60 { return }
            if let lastAttempt, date.timeIntervalSince(lastAttempt) >= 0,
               date.timeIntervalSince(lastAttempt) < 60 { return }
        }
        isLoading = true
        lastAttempt = date
        defer { isLoading = false }
        do {
            let loaded = try await fetch()
            try Task.checkCancellation()
            let validated = try Self.validated(loaded)
            let fetchedAt = now()
            guides = validated
            lastUpdated = fetchedAt
            message = nil
            if let cacheURL {
                do {
                    let data = try JSONEncoder().encode(Cache(schemaVersion: 1, fetchedAt: fetchedAt, guides: validated))
                    try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(),
                                                            withIntermediateDirectories: true)
                    try data.write(to: cacheURL, options: .atomic)
                } catch {
                    message = "Articles updated, but this phone couldn’t save them for later."
                }
            }
        } catch is CancellationError {
            lastAttempt = nil
        } catch {
            if Task.isCancelled {
                lastAttempt = nil
                return
            }
            message = guides.isEmpty
                ? "Couldn’t load AAD articles. Please try again."
                : "Couldn’t refresh AAD. Showing saved article links."
        }
    }

    private static func validated(_ guides: [GuideItem]) throws -> [GuideItem] {
        try ExploreGuideCatalog(data: JSONEncoder().encode(guides)).guides
    }
}
