import Foundation

/// The catalog screen and Explore search the same source fields before detail conversion.
enum ProductCatalogSearch {
    static func filter(_ products: [DemoProduct], query: String,
                       category: DemoProductCategory? = nil) -> [DemoProduct] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return products.filter { product in
            guard category == nil || product.category == category else { return false }
            guard !query.isEmpty else { return true }
            let fields = [product.name, product.brand, product.subtype,
                          product.category.rawValue, product.category.displayName,
                          ProductCategory(demoCategory: product.category).rawValue]
                + product.ingredients
                + (product.spf.map { ["SPF " + String($0)] } ?? [])
            return fields.contains { $0.localizedStandardContains(query) }
        }
    }

    static func details(_ products: [DemoProduct], query: String) -> [ProductDetailItem] {
        filter(products, query: query).map(ProductDetailItem.init(demoProduct:))
    }
}
