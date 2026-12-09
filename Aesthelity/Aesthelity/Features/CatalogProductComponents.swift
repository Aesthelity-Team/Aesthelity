//
//  CatalogProductComponents.swift
//  Aesthelity
//
//  Shared catalog presentation used by Explore (and the standalone catalog
//  screen): one product card, category thumbnail, category chips, and the
//  add-to-routine sheet. Pure presentation; no loading and no storage writes
//  except the explicit "add to routine" action.
//

import SwiftUI

// MARK: - Presentation helpers (pure, unit-testable)

enum CatalogPresentation {
    /// "Cleanser · Cleansers" reads as a duplicate. Show the subtype alone when it
    /// just restates the category, otherwise "Subtype · Category".
    static func typeLabel(for product: DemoProduct) -> String {
        let subtype = product.subtype.trimmingCharacters(in: .whitespacesAndNewlines)
        let category = product.category.displayName
        guard !subtype.isEmpty else { return category }
        let subtypeStem = stem(subtype)
        let categoryStem = stem(category)
        if subtypeStem == categoryStem || subtypeStem.contains(categoryStem) {
            return subtype.capitalized
        }
        return subtype.capitalized + " · " + category
    }

    private static func stem(_ text: String) -> String {
        var value = text.lowercased()
        if value.hasSuffix("s") { value.removeLast() }
        return value
    }

    /// Explore shows catalog cards for the Products scope, and for All only while
    /// the query is non-blank. Guides never shows catalog cards or category controls.
    static func showsCatalogResults(scope: ExploreSearchScope, query: String) -> Bool {
        switch scope {
        case .products: return true
        case .all: return !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .guides: return false
        }
    }

    static func toastMessage(for period: RoutinePeriod) -> String {
        "Added to \(period == .am ? "AM" : "PM") routine"
    }

    /// Saves to the routine (or hands off to the caller) and returns the toast text.
    @MainActor
    static func addToRoutine(
        _ product: DemoProduct,
        period: RoutinePeriod,
        handler: ((DemoProduct, RoutinePeriod) -> Void)?
    ) -> String {
        if let handler {
            handler(product, period)
            return toastMessage(for: period)
        }
        let category = ProductCategory(demoCategory: product.category)
        let detail = ProductDatabase.shared.detail(forDemoProduct: product)
        do {
            _ = try RoutineStore.shared.addProduct(
                title: product.name,
                subtitle: "\(product.brand) · \(category.rawValue)",
                period: period,
                productId: detail.id,
                product: RoutineProductSnapshot(product)
            )
            return toastMessage(for: period)
        } catch {
            return "Could not save to your \(period == .am ? "AM" : "PM") routine. Please try again."
        }
    }
}

// MARK: - Category thumbnail

struct CatalogCategoryThumbnail: View {
    let category: DemoProductCategory

    var body: some View {
        let (icon, color): (String, Color) = {
            switch category {
            case .cleanser: return ("drop.fill", Color(hex: "#7C83BC"))
            case .toner: return ("sparkles", Color(hex: "#87B38D"))
            case .serum: return ("flame.fill", Color(hex: "#E09F67"))
            case .moisturizer: return ("cloud.sun.fill", Color(hex: "#729B79"))
            case .sunscreen: return ("sun.max.fill", Color(hex: "#DDA15E"))
            case .treatment: return ("cross.case.fill", Color(hex: "#B284BE"))
            case .mist: return ("wind", Color(hex: "#64B5F6"))
            case .mask: return ("theatermasks.fill", Color(hex: "#BA68C8"))
            }
        }()

        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(color.opacity(0.15))
                .frame(width: 48, height: 48)
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundStyle(color)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Product thumbnail (photo when we have one, category icon otherwise)

struct CatalogProductThumbnail: View {
    let product: DemoProduct

    /// Only plain https links are loaded; anything else keeps the category icon.
    static func photoURL(for product: DemoProduct) -> URL? {
        guard let raw = product.imageUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: raw), url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false else { return nil }
        return url
    }

    var body: some View {
        if let url = Self.photoURL(for: product) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFit()
                        .padding(3)
                        .frame(width: 48, height: 48)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color(hex: "#DFD8F5"), lineWidth: 1))
                        .accessibilityHidden(true)
                default:
                    // Loading and failure both show the icon, so the card never has a hole.
                    CatalogCategoryThumbnail(category: product.category)
                }
            }
            .frame(width: 48, height: 48)
        } else {
            CatalogCategoryThumbnail(category: product.category)
        }
    }
}

// MARK: - Ingredient status badge (darker text for contrast on white)

struct CatalogIngredientStatusBadge: View {
    let product: DemoProduct

    var body: some View {
        switch product.ingredientListStatus {
        case .complete:
            badge("checkmark.circle.fill", "\(product.ingredients.count) ingredients", "#2F6B55")
        case .partial:
            badge("exclamationmark.circle.fill", "Partial ingredients", "#8A4F0F")
        case .unavailable:
            badge("questionmark.circle.fill", "Ingredients unavailable", "#A63D2F")
        }
    }

    private func badge(_ icon: String, _ text: String, _ hex: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 11))
            Text(text).font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(Color(hex: hex))
    }
}

// MARK: - Product card

/// The one catalog product card. Navigation and "+ Routine" are sibling buttons
/// (never nested), so each has its own hit area and accessibility element.
struct CatalogProductCard: View {
    let product: DemoProduct
    var identifier: String? = nil
    let onSelect: () -> Void
    let onAddToRoutine: () -> Void

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Button(action: onSelect) {
                HStack(spacing: 14) {
                    CatalogProductThumbnail(product: product)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(product.brand.uppercased())
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Color(hex: "#5F65A0"))
                                .tracking(0.5)
                            Spacer()
                            if let spf = product.spf {
                                Text("SPF \(spf)")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(Color(hex: "#8A4F0F"))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color(hex: "#FFF4ED"))
                                    .clipShape(Capsule())
                            }
                        }

                        Text(product.name)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color(hex: "#222538"))
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)

                        Text(CatalogPresentation.typeLabel(for: product))
                            .font(.system(size: 12))
                            .foregroundStyle(Color(hex: "#5F6380"))

                        HStack(spacing: 8) {
                            CatalogIngredientStatusBadge(product: product)
                            Spacer(minLength: 8)
                            // Reserves room for the sibling "+ Routine" button below.
                            Color.clear.frame(width: 86, height: 26)
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(identifier ?? "catalog.productRow.\(product.id)")

            Button(action: onAddToRoutine) {
                HStack(spacing: 4) {
                    Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                    Text("Routine").font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(Color(hex: "#3F4678"))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(hex: "#DFD8F5").opacity(0.8))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(14)
            .accessibilityLabel("Add \(product.name) to routine")
            .accessibilityIdentifier("catalog.addToRoutine.\(product.id)")
        }
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color(hex: "#DFD8F5"), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.02), radius: 4, x: 0, y: 2)
    }
}

// MARK: - Category chips

struct CatalogCategoryChips: View {
    let products: [DemoProduct]
    @Binding var selectedCategory: DemoProductCategory?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("All (\(products.count))", isSelected: selectedCategory == nil, id: "catalog.filter.all") {
                    selectedCategory = nil
                }
                ForEach(DemoProductCategory.allCases, id: \.self) { category in
                    let count = products.filter { $0.category == category }.count
                    chip("\(category.displayName) (\(count))",
                         isSelected: selectedCategory == category,
                         id: "catalog.filter.\(category.rawValue)") {
                        selectedCategory = selectedCategory == category ? nil : category
                    }
                }
            }
            .padding(.horizontal, 20)
        }

    }

    private func chip(_ title: String, isSelected: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: isSelected ? .bold : .medium))
                .foregroundStyle(isSelected ? Color.white : Color(hex: "#50578F"))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(isSelected ? Color(hex: "#50578F") : Color.white)
                .clipShape(Capsule())
                .overlay(Capsule().stroke(Color(hex: "#DFD8F5"), lineWidth: isSelected ? 0 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

// MARK: - Add to routine sheet + toast

struct CatalogAddToRoutineSheet: View {
    let product: DemoProduct
    let onChoose: (RoutinePeriod) -> Void

    var body: some View {
        VStack(spacing: 20) {
            Capsule()
                .fill(Color.gray.opacity(0.3))
                .frame(width: 36, height: 4)
                .padding(.top, 12)

            VStack(spacing: 6) {
                Text("Add to Routine")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Color(hex: "#222538"))
                Text(product.name)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color(hex: "#5F6380"))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }

            VStack(spacing: 12) {
                row(icon: "sun.max.fill", tint: "#E09F67", title: "Morning Routine (AM)",
                    detail: "Best for cleansers, antioxidants, and daily SPF",
                    id: "catalog.addSheet.am") { onChoose(.am) }
                row(icon: "moon.stars.fill", tint: "#50578F", title: "Evening Routine (PM)",
                    detail: "Best for double cleansing, retinoids, and barrier creams",
                    id: "catalog.addSheet.pm") { onChoose(.pm) }
            }
            .padding(.horizontal, 20)

            Spacer()
        }
        .presentationDetents([.height(300)])
    }

    private func row(icon: String, tint: String, title: String, detail: String,
                     id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Image(systemName: icon)
                    .foregroundStyle(Color(hex: tint))
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color(hex: "#222538"))
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(hex: "#5F6380"))
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(hex: "#8E92BC"))
            }
            .padding(16)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color(hex: "#DFD8F5"), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

struct CatalogRoutineToast: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(hex: "#50578F"))
            .clipShape(Capsule())
            .shadow(radius: 6)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
