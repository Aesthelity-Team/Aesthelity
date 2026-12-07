import Foundation
import Testing
@testable import Aesthelity

@MainActor
struct ExploreGuideStoreTests {
    private func articles(_ title: String = "Updated title") -> [GuideItem] {
        [AADArticleImporter.article(title: title,
                                   url: URL(string: AADArticleImporter.listingURL.absoluteString + "/example")!)]
    }

    @Test func failedRefreshRetainsBundledCardsAndRetriesOnlyWhenRequested() async throws {
        let bundled = try ExploreGuideCatalog.load().guides
        var attempts = 0
        let store = ExploreGuideStore(cacheURL: nil, bundled: bundled, fetch: {
            attempts += 1
            throw URLError(.notConnectedToInternet)
        })
        await store.refresh()
        #expect(store.guides == bundled)
        #expect(store.message?.contains("saved article links") == true)
        await store.refresh()
        #expect(attempts == 1)
        await store.refresh(force: true)
        #expect(attempts == 2)
        #expect(!store.isLoading)
    }

    @Test func successfulRefreshPersistsAndReopensAndRespectsDailyFreshness() async throws {
        let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = directory.appendingPathComponent("articles.json")
        let loaded = articles()
        let date = Date()
        var attempts = 0
        let store = ExploreGuideStore(cacheURL: cache, now: { date }, fetch: {
            attempts += 1
            return loaded
        })
        await store.refresh()
        #expect(store.guides == loaded && store.message == nil)
        #expect(store.lastUpdated == date)
        await store.refresh()
        #expect(attempts == 1)
        let reopened = ExploreGuideStore(cacheURL: cache, now: { date }, fetch: {
            Issue.record("A fresh cached catalog should not need a network request")
            return []
        })
        #expect(reopened.guides == loaded)
        await reopened.refresh()
        #expect(reopened.message == nil)
    }

    @Test func staleCacheRefreshFailureAndMalformedResultsNeverReplaceLastGoodCards() async throws {
        let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = directory.appendingPathComponent("articles.json")
        let previous = articles("Saved title")
        let date = Date()
        let first = ExploreGuideStore(cacheURL: cache, now: { date }, fetch: { previous })
        await first.refresh()
        let reopened = ExploreGuideStore(cacheURL: cache, now: { date.addingTimeInterval(86_401) }, fetch: { [] })
        await reopened.refresh()
        #expect(reopened.guides == previous)
        #expect(reopened.message != nil)
        let disk = ExploreGuideStore(cacheURL: cache)
        #expect(disk.guides == previous)
    }

    @Test func corruptCacheFallsBackAndSuccessfulRetryClearsError() async throws {
        let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cache = directory.appendingPathComponent("articles.json")
        try Data("broken JSON".utf8).write(to: cache)
        var fail = true
        let loaded = articles()
        let store = ExploreGuideStore(cacheURL: cache, fetch: {
            if fail { throw URLError(.timedOut) }
            return loaded
        })
        #expect(store.guides == (try ExploreGuideCatalog.load().guides))
        await store.refresh()
        #expect(store.message != nil)
        fail = false
        await store.refresh(force: true)
        #expect(store.guides == loaded && store.message == nil)
    }

    @Test func cancellationKeepsExistingCardsAndDoesNotBecomeAnOfflineError() async {
        let loaded = articles()
        let store = ExploreGuideStore(cacheURL: nil, bundled: loaded, fetch: { throw CancellationError() })
        await store.refresh()
        #expect(store.guides == loaded && store.message == nil)
        #expect(!store.isLoading && store.lastUpdated == nil)
    }

    @Test func cacheWriteFailureStillShowsLiveCardsAndExplainsPersistenceFailure() async throws {
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("blocks parent directory".utf8).write(to: file)
        let loaded = articles()
        let store = ExploreGuideStore(cacheURL: file.appendingPathComponent("articles.json"), fetch: { loaded })
        await store.refresh()
        #expect(store.guides == loaded)
        #expect(store.message?.contains("couldn’t save") == true)
    }

    @Test func overlappingRefreshesDoNotIssueDuplicateRequests() async {
        var resume: CheckedContinuation<[GuideItem], Error>?
        var attempts = 0
        let loaded = articles()
        let store = ExploreGuideStore(cacheURL: nil, fetch: {
            attempts += 1
            return try await withCheckedThrowingContinuation { resume = $0 }
        })
        let task = Task { await store.refresh() }
        while resume == nil { await Task.yield() }
        await store.refresh(force: true)
        #expect(attempts == 1)
        resume?.resume(returning: loaded)
        await task.value
        #expect(store.guides == loaded)
    }
}
