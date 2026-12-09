//
//  ExploreView.swift
//  Aesthelity
//
//  Explore Screen for Aesthelity Skincare Routine Optimizer with Search,
//  Catalog Products, and AAD Article Links.
//

import SwiftUI

// MARK: - Explore Search Scope

public enum ExploreSearchScope: String, CaseIterable, Identifiable {
    case all = "All"
    case guides = "Guides"
    case products = "Products"
    
    public var id: String { rawValue }
}

// MARK: - Guide Card View

public struct GuideCardView: View {
    public let guide: GuideItem
    public var onRead: (() -> Void)?
    
    public init(guide: GuideItem, onRead: (() -> Void)? = nil) {
        self.guide = guide
        self.onRead = onRead
    }
    
    public var body: some View {
        Button(action: {
            onRead?()
        }) {
            HStack(spacing: 14) {
                // Sage green square icon
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(hex: "#A3B18A"))
                    .frame(width: 48, height: 48)
                    .overlay {
                        Image(systemName: "doc.text")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(Constants.semanticInkAccent)
                            .accessibilityHidden(true)
                    }
                
                // Title & Read metadata
                VStack(alignment: .leading, spacing: 4) {
                    Text(guide.title)
                        .scaledFont(size: 15, weight: .bold)
                        .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.16))
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                    
                    Text(guide.category)
                        .font(.caption)
                        .foregroundStyle(Color(red: 0.40, green: 0.28, blue: 0.20))
                    Text(guide.source)
                        .scaledFont(size: 13, weight: .regular)
                        .foregroundStyle(Color(red: 0.44, green: 0.35, blue: 0.38))
                        .fixedSize(horizontal: false, vertical: true)
                    Label("Read more on AAD", systemImage: "arrow.up.right.square")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(red: 0.40, green: 0.28, blue: 0.20))
                }

                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
            .background(
                LinearGradient(
                    colors: [
                        Color(red: 0.97, green: 0.80, blue: 0.84),
                        Color(red: 0.94, green: 0.72, blue: 0.78)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(Constants.semanticLineHairline, lineWidth: 1))
            .shadow(color: Color.black.opacity(0.04), radius: 4, x: 0, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("explore-guide-\(guide.id.uuidString)")
        .accessibilityValue(guide.articleURL?.absoluteString ?? "")
        .accessibilityHint("Opens the original article on aad.org. Internet connection required.")
    }
}

// MARK: - Main ExploreView

public struct ExploreView: View {
    // Layout and container flags
    public var showsTabBar: Bool
    public var fullScreenFrame: Bool
    public var onSelectTab: ((Int) -> Void)?
    
    // Search & Filter State
    @State public var searchText: String
    @State public var selectedScope: ExploreSearchScope
    @State private var showsMoreCatalogProducts = false
    @State public var selectedArticleDetail: ArticleDetailItem?
    @State public var selectedGuide: GuideItem?
    @State public var selectedProductDetail: ProductDetailItem?
    @State public var selectedCatalogCategory: DemoProductCategory?
    @State private var productForRoutineSheet: DemoProduct?
    @State private var routineToastMessage: String?
    @State private var didRequestInitialCatalogLoad = false
    
    // Guide and Catalog Sources
    @StateObject private var guideStore = ExploreGuideStore(
        cacheURL: ProductCatalogStore.usesBundledCatalogForTests ? nil : ExploreGuideStore.defaultCacheURL
    )
    @StateObject private var productCatalog = ProductCatalogStore.shared
    private let suppliedCatalogProducts: [DemoProduct]?
    private let loadsLiveCatalog: Bool

    @State private var externalGuide: GuideItem?
    public var guides: [GuideItem] { guideStore.guides }
    
    // Color Palette Constants
    private let brandInk = Color(red: 0.26, green: 0.16, blue: 0.11)
    private let mutedInk = Color(red: 0.44, green: 0.31, blue: 0.22)
    private let accentInk = Color(red: 0.31, green: 0.34, blue: 0.56)
    private let lilacBorder = Color(red: 0.49, green: 0.51, blue: 0.74)
    private let hairlineColor = Color(red: 0.85, green: 0.81, blue: 0.94)
    
    // Quick suggestion topics
    private let quickTopics = ["SPF", "Vitamin C", "Niacinamide", "Retinol", "Ceramides", "Cleanser"]
    
    public init(
        showsTabBar: Bool = true,
        fullScreenFrame: Bool = true,
        searchText: String = "",
        selectedScope: ExploreSearchScope = .all,
        selectedArticleDetail: ArticleDetailItem? = nil,
        selectedGuide: GuideItem? = nil,
        selectedProductDetail: ProductDetailItem? = nil,
        selectedCatalogCategory: DemoProductCategory? = nil,
        onSelectTab: ((Int) -> Void)? = nil,
        catalogProducts: [DemoProduct]? = nil
    ) {
        self.showsTabBar = showsTabBar
        self.fullScreenFrame = fullScreenFrame
        self._searchText = State(initialValue: searchText)
        self._selectedScope = State(initialValue: selectedScope)
        self._selectedArticleDetail = State(initialValue: selectedArticleDetail)
        self._selectedGuide = State(initialValue: selectedGuide)
        self._selectedProductDetail = State(initialValue: selectedProductDetail)
        self._selectedCatalogCategory = State(initialValue: selectedCatalogCategory)
        self.onSelectTab = onSelectTab
        self.suppliedCatalogProducts = catalogProducts
        self.loadsLiveCatalog = catalogProducts == nil && !ProductCatalogStore.usesBundledCatalogForTests
        
    }
    
    // MARK: - Search Filtering Logic
    
    public var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    
    public var isSearching: Bool {
        !trimmedQuery.isEmpty
    }
    
    public var filteredGuides: [GuideItem] {
        ExploreGuideCatalog.search(guides, query: searchText)
    }
    
    /// Catalog matches for the current query and category chip, verified products first.
    /// Local filtering only: typing, scope and category changes never fetch.
    var catalogMatches: [DemoProduct] {
        ProductCatalogSearch.filter(availableCatalogProducts, query: searchText, category: selectedCatalogCategory)
    }

    public var filteredProducts: [ProductDetailItem] {
        catalogMatches.map(ProductDetailItem.init(demoProduct:))
    }

    private var showsCatalogResults: Bool {
        CatalogPresentation.showsCatalogResults(scope: selectedScope, query: searchText)
    }

    private var availableCatalogProducts: [DemoProduct] {
        suppliedCatalogProducts ?? productCatalog.products ?? Self.bundledCatalogProducts
    }

    private static let bundledCatalogProducts = (try? DemoCatalog.load().products) ?? []

    public var totalResultsCount: Int {
        switch selectedScope {
        case .all:
            return filteredGuides.count + filteredProducts.count
        case .guides:
            return filteredGuides.count
        case .products:
            return filteredProducts.count
        }
    }
    
    // MARK: - Body View
    
    public var body: some View {
        if let product = selectedProductDetail {
            ProductDetailView(
                product: product,
                backTitle: selectedArticleDetail != nil || selectedGuide != nil ? "Guide" : "Explore",
                showsTabBar: showsTabBar,
                fullScreenFrame: fullScreenFrame,
                onBack: {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        selectedProductDetail = nil
                    }
                },
                onSelectTab: onSelectTab
            )
        } else if let article = selectedArticleDetail {
            ArticleDetailView(
                article: article,
                showsTabBar: showsTabBar,
                fullScreenFrame: fullScreenFrame,
                onBack: {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        selectedArticleDetail = nil
                    }
                },
                onSelectTab: onSelectTab,
                onSelectProduct: { product in
                    withAnimation(.easeInOut(duration: 0.2)) {
                        selectedProductDetail = product
                    }
                }
            )
        } else if let guide = selectedGuide {
            guideDetailView(for: guide)
        } else {
            mainExploreView
        }
    }
    
    // MARK: - Main Explore View
    
    private var mainExploreView: some View {
        GeometryReader { viewport in
            VStack(alignment: .leading, spacing: 0) {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        // Header Section
                        headerSection
                    
                        // Search Bar
                        searchBar
                    
                        // Search Scope Pills
                        searchScopePills
                    
                        if selectedScope == .all || selectedScope == .guides { articleRefreshStatus }

                        if !isSearching && selectedScope == .all {
                            VStack(alignment: .leading, spacing: 8) {
                                if productCatalog.isLoading || productCatalog.message != nil {
                                    productCatalogStatus
                                }
                                quickTopicsSection
                                if !guides.isEmpty { featuredGuideCard }
                            }
                            if guides.count > 1 { guideCardsList }
                        } else {
                            if (selectedScope == .all || selectedScope == .products)
                                && (productCatalog.isLoading || productCatalog.message != nil) {
                                productCatalogStatus
                            }
                            searchResultsSection
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                    .padding(.bottom, showsTabBar ? 24 : 36)
                    .frame(width: viewport.size.width, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .accessibilityIdentifier("explore-scroll")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if let toast = routineToastMessage {
                        CatalogRoutineToast(message: toast)
                            .padding(.bottom, 16)
                            .accessibilityIdentifier("explore-routine-toast")
                    }
                }
                .animation(.easeInOut(duration: 0.25), value: routineToastMessage)
            
                // Bottom Tab Bar
                if showsTabBar {
                    exploreTabBar
                        .dynamicTypeSize(...DynamicTypeSize.xLarge) // as system tab bars do
                }
            }
            .frame(width: viewport.size.width, height: viewport.size.height, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Constants.semanticSurfaceBase)
        .task {
            // Returning from a product detail rebuilds this screen; only the first
            // appearance asks the shared store (which also applies its own cache).
            let loadProducts = !didRequestInitialCatalogLoad
            didRequestInitialCatalogLoad = true
            async let articles: Void = refreshArticles()
            if loadProducts { await refreshProducts() }
            await articles
        }
        .sheet(item: $productForRoutineSheet) { product in
            CatalogAddToRoutineSheet(product: product) { period in
                routineToastMessage = CatalogPresentation.addToRoutine(product, period: period, handler: nil)
                productForRoutineSheet = nil
                Task {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    routineToastMessage = nil
                }
            }
        }
        .refreshable {
            async let articles: Void = refreshArticles(force: true)
            async let products: Void = refreshProducts(force: true)
            _ = await (articles, products)
        }
        .sheet(item: $externalGuide) { guide in
            if let url = guide.articleURL {
                ExploreArticleBrowser(url: url, onDismiss: { externalGuide = nil })
                    .ignoresSafeArea()
            }
        }
    }

    private func refreshArticles(force: Bool = false) async {
        guard !ProductCatalogStore.usesBundledCatalogForTests else { return }
        await guideStore.refresh(force: force)
    }

    private func refreshProducts(force: Bool = false) async {
        guard loadsLiveCatalog else { return }
        await productCatalog.load(force: force)
    }

    private var productCatalogStatus: some View {
        VStack(alignment: .leading, spacing: 8) {
            if productCatalog.isLoading {
                ProgressView("Loading products…")
                    .accessibilityIdentifier("explore-products-loading")
            }
            if let message = productCatalog.message {
                Text(message).font(.footnote)
                    .accessibilityIdentifier("explore-products-message")
            }

        }
    }

    private var articleRefreshStatus: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Articles from the American Academy of Dermatology. Full articles open online.")
                .font(.footnote)
                .foregroundStyle(Color(red: 0.40, green: 0.28, blue: 0.20))
            if guideStore.isLoading {
                ProgressView("Updating AAD articles…")
                    .accessibilityIdentifier("explore-articles-loading")
            }
            if let message = guideStore.message {
                Text(message).font(.footnote)
                    .accessibilityIdentifier("explore-articles-message")
                Button("Retry article refresh") { Task { await guideStore.refresh(force: true) } }
                    .accessibilityIdentifier("explore-articles-retry")
            }
        }
    }

    // MARK: - 1. Header Section
    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            PrimaryTabTitle(title: "Explore")
            
            Text("Learn skincare science and routine basics.")
                .scaledFont(size: 15, weight: .regular)
                .foregroundStyle(Constants.semanticInkSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    
    // MARK: - 2. Search Bar
    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.16))
            
            TextField("Search guides and products", text: $searchText)
                .scaledFont(size: 15, weight: .regular)
                .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.16))
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("explore-search")
            
            if !searchText.isEmpty {
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        searchText = ""
                    }
                }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Color(red: 0.38, green: 0.33, blue: 0.47))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .accessibilityIdentifier("explore-clear-search")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 50)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(hairlineColor, lineWidth: 1.5)
        )
    }
    
    // MARK: - 3. Search Scope Pills
    private var searchScopePills: some View {
        HStack(spacing: 8) {
            ForEach(ExploreSearchScope.allCases) { scope in
                Button(action: {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.75)) {
                        selectedScope = scope
                    }
                }) {
                    Text(scope.rawValue)
                        .scaledFont(size: 13, weight: selectedScope == scope ? .semibold : .medium)
                        .foregroundStyle(selectedScope == scope ? Color.white : accentInk)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(
                            selectedScope == scope
                                ? accentInk
                                : Color.white
                        )
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .stroke(selectedScope == scope ? Color.clear : hairlineColor, lineWidth: 1.2)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("explore-scope-\(scope.rawValue.lowercased())")
            }
            Spacer()
        }
    }

    // MARK: - 4. Quick Suggestions / Popular Topics
    private var quickTopicsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Popular Searches")
                .scaledFont(size: 14, weight: .semibold)
                .foregroundStyle(mutedInk)
            
            ExploreTopicLayout(spacing: 8) {
                ForEach(quickTopics, id: \.self) { topic in
                    Button(action: {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            searchText = topic
                        }
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkle")
                                .font(.system(size: 10))
                                .foregroundStyle(accentInk)
                            Text(topic)
                                .scaledFont(size: 13, weight: .medium)
                                .foregroundStyle(brandInk)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.white)
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .stroke(hairlineColor, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("explore-topic-\(topic)")
                }
            }
        }
    }
    
    // MARK: - 5. Featured Guide Card
    private var featuredGuideCard: some View {
        Button(action: {
            if let guide = guides.first { openGuide(guide) }
        }) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("FEATURED ARTICLE")
                        .scaledFont(size: 11, weight: .bold)
                        .tracking(0.8)
                        .foregroundStyle(mutedInk)
                    Spacer()
                    Image(systemName: "arrow.right.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(mutedInk)
                }
                
                Text(guides.first?.title ?? "")
                    .scaledFont(size: 22, weight: .bold)
                    .foregroundStyle(brandInk)
                    .lineSpacing(2)
                
                Text(guides.first?.source ?? "")
                    .scaledFont(size: 13, weight: .medium)
                    .foregroundStyle(accentInk)
                Label("Read more on AAD", systemImage: "arrow.up.right.square")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(brandInk)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(red: 1.00, green: 0.84, blue: 0.73))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(Constants.semanticLineHairline, lineWidth: 1))
            .shadow(color: Color.black.opacity(0.04), radius: 4, x: 0, y: 2)
        }
        .buttonStyle(.plain)
    }
    
    // MARK: - 6. Guide Cards List
    private var guideCardsList: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("AAD Articles")
                .scaledFont(size: 18, weight: .bold)
                .foregroundStyle(brandInk)
            
            VStack(spacing: 12) {
                ForEach(isSearching || selectedScope != .all ? guides : Array(guides.dropFirst())) { guide in
                    GuideCardView(guide: guide) {
                        openGuide(guide)
                    }
                }
            }
        }
    }
    
    // MARK: - 7. Search Results Section
    private var searchResultsSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            // Results Summary
            HStack {
                Text(isSearching ? "Results for \"\(trimmedQuery)\"" : selectedScope.rawValue)
                    .scaledFont(size: 16, weight: .bold)
                    .foregroundStyle(brandInk)
                
                Spacer()
                
                Text("\(totalResultsCount) found")
                    .scaledFont(size: 13, weight: .semibold)
                    .foregroundStyle(accentInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.white)
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .stroke(hairlineColor, lineWidth: 1)
                    )
            }
            
            if showsCatalogResults {
                CatalogCategoryChips(products: availableCatalogProducts, selectedCategory: $selectedCatalogCategory)
                    .padding(.horizontal, -20)
            }

            if totalResultsCount == 0 {
                if productCatalog.isLoading && (selectedScope == .all || selectedScope == .products) {
                    Text("Checking the product catalog for matches…")
                        .font(.subheadline).foregroundStyle(AppTheme.Semantic.inkSecondary)
                } else {
                    emptySearchState
                }
            } else {
                // Section: Guides
                if (selectedScope == .all || selectedScope == .guides) && !filteredGuides.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        // The summary row already names a single-scope list; only All needs section headings.
                        if selectedScope == .all {
                            Text("Guides (\(filteredGuides.count))")
                                .accessibilityIdentifier("explore-guides-heading")
                                .scaledFont(size: 16, weight: .bold)
                                .foregroundStyle(brandInk)
                        }
                        
                        ForEach(filteredGuides) { guide in
                            GuideCardView(guide: guide) {
                                openGuide(guide)
                            }
                        }
                    }
                }
                
                // Section: Products (shared catalog card)
                if showsCatalogResults && !catalogMatches.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        if selectedScope == .all {
                            Text("Products (\(catalogMatches.count))")
                                .accessibilityIdentifier("explore-products-heading")
                                .scaledFont(size: 16, weight: .bold)
                                .foregroundStyle(brandInk)
                        }
                        
                        let products = catalogMatches
                        let verified = products.filter(ProductCatalogSearch.isVerified)
                        if !isSearching, !verified.isEmpty, verified.count < products.count {
                            ForEach(verified) { product in catalogCard(for: product) }
                            DisclosureGroup("More products (\(products.count - verified.count))", isExpanded: $showsMoreCatalogProducts) {
                                ForEach(products.filter { !ProductCatalogSearch.isVerified($0) }) { product in
                                    catalogCard(for: product)
                                }
                            }
                        } else {
                            ForEach(products) { product in catalogCard(for: product) }
                        }
                    }
                }
            }
        }
    }
    
    // MARK: - Open Guide Helper
    private func openGuide(_ guide: GuideItem) {
        withAnimation(.easeInOut(duration: 0.2)) {
            if let url = guide.articleURL,
               AADArticleImporter.articleURL(url.absoluteString) == url {
                externalGuide = guide
            }
        }
    }
    
    // MARK: - Catalog Product Card (shared with the catalog screen)
    private func catalogCard(for product: DemoProduct) -> some View {
        CatalogProductCard(
            product: product,
            identifier: "explore-product-\(product.id)",
            onSelect: {
                withAnimation(.easeInOut(duration: 0.2)) {
                    selectedProductDetail = ProductDetailItem(demoProduct: product)
                }
            },
            onAddToRoutine: { productForRoutineSheet = product }
        )
    }
    
    // MARK: - Empty Search State
    private var emptySearchState: some View {
        VStack(spacing: 14) {
            Image(systemName: "magnifyingglass.circle")
                .font(.system(size: 48))
                .foregroundStyle(accentInk.opacity(0.7))
                .padding(.top, 24)
            
            Text(isSearching ? "No results for \"\(trimmedQuery)\"" : "No products in this category")
                .accessibilityIdentifier("explore-empty-results")
                .scaledFont(size: 18, weight: .bold)
                .foregroundStyle(brandInk)
            
            Text("Try searching for SPF, Vitamin C, Niacinamide, Retinol, or Cleanser.")
                .scaledFont(size: 14)
                .foregroundStyle(Color(red: 0.44, green: 0.35, blue: 0.38))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
            
            Button(action: {
                withAnimation(.easeInOut(duration: 0.15)) {
                    searchText = ""
                    selectedCatalogCategory = nil
                }
            }) {
                Text(selectedCatalogCategory == nil ? "Clear Search" : "Reset Filters")
                    .scaledFont(size: 14, weight: .semibold)
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Color(red: 0.40, green: 0.28, blue: 0.20))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .background(Color.white.opacity(0.8))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(hairlineColor, lineWidth: 1)
        )
    }
    
    // MARK: - Guide Detail View
    public func guideDetailView(for guide: GuideItem) -> some View {
        ArticleDetailView(
            article: guide.articleDetail(), showsTabBar: showsTabBar,
            fullScreenFrame: fullScreenFrame,
            onBack: { selectedGuide = nil }, onSelectTab: onSelectTab,
            onSelectProduct: { selectedProductDetail = $0 }
        )
    }

    // MARK: - Bottom Tab Bar
    private var exploreTabBar: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 0) {
                // Tab 0: Home
                tabButton(title: "Home", systemImage: "house", isSelected: false, index: 0)
                
                // Tab 1: Library
                tabButton(title: "Library", systemImage: "books.vertical", isSelected: false, index: 1)
                
                // Tab 2: Scan (Center Elevated Button)
                Button(action: { onSelectTab?(2) }) {
                    VStack(spacing: 4) {
                        ZStack {
                            Circle()
                                .fill(Color(red: 0.49, green: 0.51, blue: 0.74))
                                .frame(width: 56, height: 56)
                                .shadow(color: Color.black.opacity(0.15), radius: 4, x: 0, y: 2)
                            
                            Image(systemName: "viewfinder")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.16))
                        }
                        
                        Text("Scan")
                            .scaledFont(size: 12, weight: .medium)
                            .foregroundStyle(mutedInk)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 88)
                    .padding(.bottom, 4)
                }
                .buttonStyle(.plain)
                
                // Tab 3: Explore (Active)
                tabButton(title: "Explore", systemImage: "magnifyingglass", isSelected: true, index: 3)
                
                // Tab 4: Profile
                tabButton(title: "Profile", systemImage: "person", isSelected: false, index: 4)
            }
            .frame(height: 72)
            
            // Safe Area spacer
            Color.clear
                .frame(height: 16)
        }
        .frame(height: 88)
        .frame(maxWidth: .infinity)
        .background(Color(red: 0.97, green: 0.95, blue: 0.93))
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundStyle(hairlineColor),
            alignment: .top
        )
    }
    
    private func tabButton(title: String, systemImage: String, isSelected: Bool, index: Int) -> some View {
        Button(action: { onSelectTab?(index) }) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 20))
                    .foregroundStyle(isSelected ? accentInk : mutedInk)
                    .frame(width: 24, height: 24)
                
                Text(title)
                    .scaledFont(size: 12, weight: .medium)
                    .foregroundStyle(isSelected ? accentInk : mutedInk)
                
                if isSelected {
                    Capsule()
                        .fill(accentInk)
                        .frame(width: 16, height: 4)
                } else {
                    Color.clear
                        .frame(width: 16, height: 4)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 72)
            .padding(.top, 10)
            .padding(.bottom, 8)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Default Guide & Ingredient Collections

extension ExploreView {
    private static let guideCatalog = Result { try ExploreGuideCatalog.load() }

    public static var defaultGuides: [GuideItem] {
        (try? guideCatalog.get().guides) ?? []
    }


}

// MARK: - Previews

#Preview("Explore Screen - 390x844 Frame") {
    ExploreView()
}

#Preview("Explore Screen - Article Detail (SPF Over Serum)") {
    ExploreView(selectedArticleDetail: .example)
}


/// Wrap topic chips inside Explore's viewport; no horizontal scroll container is needed.
private struct ExploreTopicLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = max(0, proposal.width ?? subviews.reduce(CGFloat.zero) {
            $0 + $1.sizeThatFits(.unspecified).width + spacing
        })
        return CGSize(width: width, height: arrangement(subviews, width: width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrangement(subviews, width: bounds.width)
        for (index, subview) in subviews.enumerated() {
            let item = layout.items[index]
            subview.place(at: CGPoint(x: bounds.minX + item.origin.x, y: bounds.minY + item.origin.y),
                          anchor: .topLeading,
                          proposal: ProposedViewSize(width: item.size.width, height: item.size.height))
        }
    }

    private func arrangement(_ subviews: Subviews, width: CGFloat) -> (items: [CGRect], height: CGFloat) {
        var items: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let naturalWidth = min(subview.sizeThatFits(.unspecified).width, width)
            let size = subview.sizeThatFits(ProposedViewSize(width: naturalWidth, height: nil))
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            items.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (items, y + rowHeight)
    }
}
