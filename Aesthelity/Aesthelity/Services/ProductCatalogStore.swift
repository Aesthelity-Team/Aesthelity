import Combine
import Foundation

@MainActor
final class ProductCatalogStore: ObservableObject {
    static let shared = ProductCatalogStore(
        minimumInterval: 60, cacheLifetime: 900, scope: currentScope,
        fetch: loadDefaultProducts
    )

    @Published private(set) var products: [DemoProduct]?
    @Published private(set) var isLoading = false
    @Published private(set) var message: String?
    private let fetch: () async throws -> [DemoProduct]
    private let scope: () -> String
    private let minimumInterval: TimeInterval
    private let cacheLifetime: TimeInterval
    private let clock: () -> Date
    private var activeScope: String?
    private var lastSuccess: Date?
    private var lastAttempt: Date?
    private var inFlight: Task<Void, Never>?
    private var requestID: UUID?

    init(minimumInterval: TimeInterval = 0, cacheLifetime: TimeInterval = 0,
         scope: @escaping () -> String = { "local" },
         clock: @escaping () -> Date = Date.init,
         fetch: @escaping () async throws -> [DemoProduct] = { try await ProductCatalogStore.loadDefaultProducts() }) {
        self.minimumInterval = minimumInterval
        self.cacheLifetime = cacheLifetime
        self.scope = scope
        self.clock = clock
        self.fetch = fetch
    }

    private static func currentScope() -> String {
        #if DEBUG && !targetEnvironment(simulator)
        if let url = try? ProtectedAPIConfiguration.baseURL(), url.scheme?.lowercased() == "https" {
            return url.absoluteString + "|" + (AccountIdentity.current()?.session ?? "signed-out")
        }
        #endif
        return "local"
    }

    private static func loadDefaultProducts() async throws -> [DemoProduct] {
        #if DEBUG && !targetEnvironment(simulator)
        if let url = try? ProtectedAPIConfiguration.baseURL(), url.scheme?.lowercased() == "https" {
            return try await AccountDataAPI.configured().catalogProducts()
        }
        #endif
        return try await BackendAnalysisAPI().loadProducts()
    }

    func load(force: Bool = false) async {
        let scopeID = scope()
        if activeScope != scopeID {
            inFlight?.cancel()
            inFlight = nil
            requestID = nil
            lastSuccess = nil
            lastAttempt = nil
            isLoading = false
            products = nil
            message = nil
            activeScope = scopeID
        }
        if let inFlight {
            await inFlight.value
            return
        }
        let now = clock()
        if !force, let lastSuccess, now.timeIntervalSince(lastSuccess) < cacheLifetime { return }
        if let lastAttempt, now.timeIntervalSince(lastAttempt) < minimumInterval { return }

        lastAttempt = now
        let id = UUID()
        requestID = id
        isLoading = true
        let work = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.requestID == id {
                    self.requestID = nil
                    self.inFlight = nil
                    self.isLoading = false
                }
            }
            do {
                let loaded = try await self.fetch()
                try Task.checkCancellation()
                guard self.requestID == id, self.scope() == scopeID else { return }
                self.products = loaded
                self.lastSuccess = self.clock()
                self.message = nil
            } catch is CancellationError {
                // Navigation or an account change isn't a catalog error.
            } catch {
                guard self.requestID == id, self.scope() == scopeID else { return }
                self.message = self.products == nil
                    ? "Live catalog unavailable. Showing bundled fictional products."
                    : "Couldn’t refresh the catalog. Showing the last loaded products."
            }
        }
        inFlight = work
        await work.value
    }

    static var usesBundledCatalogForTests: Bool {
        ProcessInfo.processInfo.arguments.contains { $0.hasSuffix("-ui-testing") }
    }
}
