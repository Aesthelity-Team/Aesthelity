//
//  ProductCatalogView.swift
//  Aesthelity
//
//  Searchable, filterable skincare product catalog with ingredient transparency
//  and routine integration.
//

import SwiftUI

/// Searchable, categorized catalog screen displaying products, ingredient transparency,
/// and direct routine addition.
public struct ProductCatalogView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public let products: [DemoProduct]
    private let loadsLiveCatalog: Bool
    @StateObject private var liveCatalog = ProductCatalogStore.shared

    private var availableProducts: [DemoProduct] {
        loadsLiveCatalog ? liveCatalog.products ?? products : products
    }
    public var onSelectProduct: ((DemoProduct) -> Void)?
    public var onAddToRoutine: ((DemoProduct, RoutinePeriod) -> Void)?
    public var onBack: (() -> Void)?
    public var showsBackButton: Bool
    public var showsTabBar: Bool
    public var fullScreenFrame: Bool
    public var onSelectTab: ((Int) -> Void)?

    // MARK: - State
    @State public var searchText: String = ""
    @State private var showsMoreProducts = false
    @State public var selectedCategory: DemoProductCategory? = nil
    @State public var selectedProduct: DemoProduct? = nil
    @State private var productForRoutineSheet: DemoProduct? = nil
    @State private var routineToastMessage: String? = nil

    public init(
        products: [DemoProduct]? = nil,
        initialSearchText: String = "",
        initialCategory: DemoProductCategory? = nil,
        onSelectProduct: ((DemoProduct) -> Void)? = nil,
        onAddToRoutine: ((DemoProduct, RoutinePeriod) -> Void)? = nil,
        onBack: (() -> Void)? = nil,
        showsBackButton: Bool = false,
        showsTabBar: Bool = false,
        fullScreenFrame: Bool = false,
        onSelectTab: ((Int) -> Void)? = nil
    ) {
        self.loadsLiveCatalog = products == nil && !ProductCatalogStore.usesBundledCatalogForTests
        if let products = products {
            self.products = products
        } else {
            self.products = (try? DemoCatalog.load().products) ?? []
        }
        self._searchText = State(wrappedValue: initialSearchText)
        self._selectedCategory = State(wrappedValue: initialCategory)
        self.onSelectProduct = onSelectProduct
        self.onAddToRoutine = onAddToRoutine
        self.onBack = onBack
        self.showsBackButton = showsBackButton
        self.showsTabBar = showsTabBar
        self.fullScreenFrame = fullScreenFrame
        self.onSelectTab = onSelectTab
    }

    // Overload for binary and call-site compatibility
    public init(
        products: [DemoProduct]?,
        onSelectProduct: ((DemoProduct) -> Void)?,
        onAddToRoutine: ((DemoProduct, RoutinePeriod) -> Void)?,
        onBack: (() -> Void)?,
        showsBackButton: Bool,
        showsTabBar: Bool,
        fullScreenFrame: Bool,
        onSelectTab: ((Int) -> Void)?
    ) {
        self.init(
            products: products,
            initialSearchText: "",
            initialCategory: nil,
            onSelectProduct: onSelectProduct,
            onAddToRoutine: onAddToRoutine,
            onBack: onBack,
            showsBackButton: showsBackButton,
            showsTabBar: showsTabBar,
            fullScreenFrame: fullScreenFrame,
            onSelectTab: onSelectTab
        )
    }

    // MARK: - Filtering Logic
    public func filteredProducts(for category: DemoProductCategory?, query: String) -> [DemoProduct] {
        ProductCatalogSearch.filter(availableProducts, query: query, category: category)
    }

    public var filteredProducts: [DemoProduct] {
        filteredProducts(for: selectedCategory, query: searchText)
    }

    public func selectProduct(_ product: DemoProduct) {
        selectedProduct = product
        onSelectProduct?(product)
    }

    public func clearSearch() {
        searchText = ""
        selectedCategory = nil
    }

    // MARK: - Body
    public var body: some View {
        Group {
            if let product = selectedProduct {
                ProductDetailView(
                    product: ProductDatabase.shared.detail(forDemoProduct: product),
                    backTitle: "Catalog",
                    showsTabBar: showsTabBar,
                    fullScreenFrame: fullScreenFrame,
                    onBack: {
                        selectedProduct = nil
                    },
                    onSelectTab: onSelectTab
                )
            } else {
                catalogContent
            }
        }
        .task {
            if loadsLiveCatalog { await liveCatalog.load() }
        }
        .sheet(item: $productForRoutineSheet) { product in
            addToRoutineSheet(for: product)
        }
        .overlay(alignment: .bottom) {
            if let toast = routineToastMessage {
                Text(toast)
                    .scaledFont(size: 14, weight: .semibold)
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color(hex: "#50578F"))
                    .clipShape(Capsule())
                    .shadow(radius: 6)
                    .padding(.bottom, 32)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotionAnimation(.easeInOut(duration: 0.25), reduceMotion: reduceMotion), value: routineToastMessage)
    }

    private var catalogContent: some View {
        VStack(spacing: 0) {
            if loadsLiveCatalog {
                HStack {
                    if liveCatalog.isLoading { ProgressView("Loading catalog…") }
                    if let message = liveCatalog.message {
                        Text(message).font(.caption)
                    } else if liveCatalog.products != nil {
                        Text("Live catalog").font(.caption)
                            .accessibilityIdentifier("catalog.live")
                    }
                    Spacer()
                    Button("Refresh") { Task { await liveCatalog.load(force: true) } }
                        .disabled(liveCatalog.isLoading)
                }
                .foregroundStyle(Constants.semanticInkPrimary)
                .padding(.horizontal, 20)
            }
            // Header bar
            HStack(spacing: 12) {
                if showsBackButton {
                    Button(action: {
                        onBack?()
                    }) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color(hex: "#50578F"))
                            .frame(width: 40, height: 40)
                            .background(Color.white)
                            .clipShape(Circle())
                            .overlay(Circle().stroke(Color(hex: "#DFD8F5"), lineWidth: 1))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Back")
                    .accessibilityIdentifier("catalog.backButton")
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Product Catalog")
                        .scaledFont(size: 24, weight: .bold)
                        .foregroundStyle(Color(hex: "#222538"))
                        .accessibilityAddTraits(.isHeader)
                    Text("\(filteredProducts.count) formulas with ingredient guidance")
                        .scaledFont(size: 13, weight: .regular)
                        .foregroundStyle(Color(hex: "#5F6380"))
                }

                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            // Search input field
            searchBar
                .padding(.horizontal, 20)
                .padding(.bottom, 12)

            // Category filter chips
            categoryChips
                .padding(.bottom, 12)

            // Catalog list or Empty State
            if filteredProducts.isEmpty {
                emptyResultsView
            } else {
                productList
            }
        }
        .background(Color(hex: "#FAFAFD").ignoresSafeArea())
    }

    // MARK: - Search Bar
    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16))
                .foregroundStyle(Color(hex: "#5F6380"))
                .accessibilityHidden(true)

            TextField("Search by name, brand, or ingredient...", text: $searchText)
                .scaledFont(size: 14)
                .accessibilityIdentifier("catalog.searchField")

            if !searchText.isEmpty {
                Button(action: {
                    searchText = ""
                }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Color(hex: "#5F6380"))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Clear search")
                .accessibilityIdentifier("catalog.clearSearchButton")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color(hex: "#DFD8F5"), lineWidth: 1)
        )
    }

    // MARK: - Category Filter Chips
    private var categoryChips: some View {
        CatalogCategoryChips(products: availableProducts, selectedCategory: $selectedCategory)
    }

    // MARK: - Product List
    private var productList: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                let products = filteredProducts
                let verified = products.filter(ProductCatalogSearch.isVerified)
                if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   !verified.isEmpty, verified.count < products.count {
                    ForEach(verified) { product in productCard(for: product) }
                    DisclosureGroup("More products (\(products.count - verified.count))", isExpanded: $showsMoreProducts) {
                        ForEach(products.filter { !ProductCatalogSearch.isVerified($0) }) { product in
                            productCard(for: product)
                        }
                    }
                } else {
                    ForEach(products) { product in productCard(for: product) }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
    }

    // MARK: - Product Card (shared with Explore)
    private func productCard(for product: DemoProduct) -> some View {
        CatalogProductCard(
            product: product,
            onSelect: { selectProduct(product) },
            onAddToRoutine: { productForRoutineSheet = product }
        )
    }

    // MARK: - Empty State (Scenario 3)
    private var emptyResultsView: some View {
        VStack(spacing: 16) {
            Spacer()

            ZStack {
                Circle()
                    .fill(Color(hex: "#DFD8F5").opacity(0.4))
                    .frame(width: 80, height: 80)

                Image(systemName: "magnifyingglass")
                    .font(.system(size: 32))
                    .foregroundStyle(Color(hex: "#50578F"))
            }
            .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("No matching products")
                    .scaledFont(size: 18, weight: .bold)
                    .foregroundStyle(Color(hex: "#222538"))
                    .accessibilityAddTraits(.isHeader)

                if !searchText.isEmpty {
                    Text("No products match \"\(searchText)\". Try searching by another active ingredient or brand.")
                        .scaledFont(size: 14)
                        .foregroundStyle(Color(hex: "#5F6380"))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                } else if selectedCategory != nil {
                    Text("No products currently cataloged in this category.")
                        .scaledFont(size: 14)
                        .foregroundStyle(Color(hex: "#5F6380"))
                        .multilineTextAlignment(.center)
                }
            }

            Button(action: {
                clearSearch()
            }) {
                Text("Reset Filters")
                    .scaledFont(size: 14, weight: .semibold)
                    .foregroundStyle(Color(hex: "#50578F"))
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(Color.white)
                    .clipShape(Capsule())
                    .overlay(
                        Capsule().stroke(Color(hex: "#DFD8F5"), lineWidth: 1)
                    )
            }
            .accessibilityIdentifier("catalog.emptyStateResetButton")
            .padding(.top, 8)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Add to Routine Sheet (shared with Explore)
    private func addToRoutineSheet(for product: DemoProduct) -> some View {
        CatalogAddToRoutineSheet(product: product) { period in
            add(product: product, to: period)
            productForRoutineSheet = nil
        }
    }

    private func add(product: DemoProduct, to period: RoutinePeriod) {
        routineToastMessage = CatalogPresentation.addToRoutine(product, period: period, handler: onAddToRoutine)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            routineToastMessage = nil
        }
    }
}
