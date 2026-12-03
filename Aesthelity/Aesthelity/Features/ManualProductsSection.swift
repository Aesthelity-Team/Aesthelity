import SwiftUI

struct ManualProductsSection: View {
    @EnvironmentObject private var store: ManualProductStore
    @ObservedObject private var routineStore = RoutineStore.shared
    @State private var showsEntry = false
    @State private var selectedProduct: ManualProduct?
    @State private var productPendingDeletion: ManualProduct?
    @State private var showDeleteFailed = false

    /// What else goes when this product is deleted, for the confirmation.
    private func deletionMessage(for product: ManualProduct) -> String {
        let names = routineStore.routines(usingManualProduct: product.id).map(\.name)
        let base = "This removes \(product.name) and its ingredient label from this phone."
        guard !names.isEmpty else { return base }
        return base + " It's also removed from \(names.count == 1 ? "this routine" : "these routines"): "
            + names.formatted(.list(type: .and)) + "."
    }

    /// Takes the product out of every routine first, then deletes it, so no step points at a
    /// product that's gone.
    private func delete(_ product: ManualProduct) {
        do {
            try routineStore.removeSteps(usingManualProduct: product.id)
            try store.delete(id: product.id)
            selectedProduct = nil
        } catch {
            showDeleteFailed = true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Your manual products").font(.headline)
                Spacer()
                Button { showsEntry = true } label: {
                    Label("Add product", systemImage: "plus")
                }
                .accessibilityIdentifier("manual-add")
            }
            if let error = store.loadError {
                Text(error).font(.footnote).foregroundStyle(.red)
            } else if store.products.isEmpty {
                Text("Add a product and its ingredient label. Entries are saved on this device.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(store.products) { product in
                Button { selectedProduct = product } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(product.name).font(.headline)
                        if let brand = product.brand { Text(brand).font(.subheadline) }
                        Text("Manually entered · Not analyzed").font(.caption)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Constants.semanticSurfaceCanvas, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("manual-product-\(product.id.uuidString)")
            }
        }
        .foregroundStyle(Constants.semanticInkBrand)
        .sheet(isPresented: $showsEntry) { ManualProductEntryView() }
        .sheet(item: $selectedProduct) { product in
            NavigationStack {
                Form {
                    Section("Product") {
                        Text(product.name)
                        if let brand = product.brand { Text(brand) }
                        Text(product.category?.rawValue.capitalized ?? "Category not specified")
                        Text("Manually entered · Not analyzed").font(.footnote)
                    }
                    Section("Original ingredient label") { Text(product.rawIngredientList).textSelection(.enabled) }
                    Section("Ingredient review") { ManualIngredientRows(ingredients: product.ingredients) }
                    Section { Text("Saved on this device. Analysis is not available yet.") }
                    Section {
                        Button("Delete product", role: .destructive) { productPendingDeletion = product }
                            .accessibilityIdentifier("manual-product-delete")
                    }
                }
                .confirmationDialog(
                    "Delete \(productPendingDeletion?.name ?? "product")?",
                    isPresented: Binding(get: { productPendingDeletion != nil },
                                         set: { if !$0 { productPendingDeletion = nil } }),
                    titleVisibility: .visible
                ) {
                    Button("Delete product", role: .destructive) {
                        if let pending = productPendingDeletion { delete(pending) }
                        productPendingDeletion = nil
                    }
                    Button("Keep product", role: .cancel) { productPendingDeletion = nil }
                } message: {
                    Text(productPendingDeletion.map(deletionMessage(for:)) ?? "")
                }
                .alert("Couldn't delete product", isPresented: $showDeleteFailed) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text("Please try again.")
                }
                .navigationTitle("Saved product")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { selectedProduct = nil }
                    }
                }
            }
        }
    }
}
