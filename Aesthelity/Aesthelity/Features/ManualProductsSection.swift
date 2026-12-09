import SwiftUI

struct ManualProductsSection: View {
    @EnvironmentObject private var store: ManualProductStore
    @State private var showsEntry = false
    @State private var selectedProduct: ManualProduct?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Your manual products").font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { showsEntry = true } label: {
                    Label("Add product", systemImage: "plus")
                }
                .tint(Constants.semanticInkAccent)
                .accessibilityIdentifier("manual-add")
            }
            if let error = store.loadError {
                Text(error).font(.footnote).foregroundStyle(Color(hex: "#B3302C"))
            } else if store.products.isEmpty {
                Text("Add a product and its ingredient label. Entries are saved on this device.")
                    .font(.subheadline).foregroundStyle(AppTheme.Semantic.inkSecondary)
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
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Constants.semanticLineHairline, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("manual-product-\(product.id.uuidString)")
            }
        }
        .foregroundStyle(Constants.semanticInkBrand)
        .sheet(isPresented: $showsEntry) { ManualProductEntryView() }
        .sheet(item: $selectedProduct) { product in
            ManualProductDetailView(productID: product.id)
        }
    }
}

struct ManualProductDetailView: View {
    let productID: UUID
    @EnvironmentObject private var store: ManualProductStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var auth = FirebaseAuthService.shared
    @ObservedObject private var routineStore = RoutineStore.shared
    @State private var showsEdit = false
    @State private var confirmsDelete = false
    @State private var deleteError: String?

    private var product: ManualProduct? { store.products.first { $0.id == productID } }

    private func deletionMessage(for product: ManualProduct) -> String {
        let names = routineStore.routines(usingManualProduct: product.id).map(\.name)
        let base = "This removes \(product.name) and its ingredient label from this phone. Any saved Library copy is kept."
        guard !names.isEmpty else { return base }
        return base + " It's also removed from \(names.count == 1 ? "this routine" : "these routines"): "
            + names.formatted(.list(type: .and)) + "."
    }

    var body: some View {
        NavigationStack {
            if let product {
                Form {
                    Section("Product") {
                        Text(product.name)
                        if let brand = product.brand { Text(brand) }
                        Text(product.category?.rawValue.capitalized ?? "Category not specified")
                        Text("Manually entered · Not analyzed").font(.footnote)
                    }
                    Section("Library") {
                        if library.isLoading { ProgressView("Loading saved status…") }
                        if let message = library.message { Text(message).foregroundStyle(Color(hex: "#B3302C")) }
                        Button(library.contains(product.libraryDetail) ? "Remove from Library" : "Save to Library") {
                            Task { await library.toggle(product.libraryDetail) }
                        }
                        .disabled(!library.canModify)
                        .accessibilityIdentifier("manual-library-save")
                        if library.contains(product.libraryDetail) {
                            Button("Update saved library copy") {
                                Task { await library.replaceSaved(product.libraryDetail) }
                            }
                            .disabled(!library.canModify)
                        }
                        if !library.hasLoaded && !library.isLoading {
                            Button("Retry saved status") { Task { await library.reload() } }
                        }
                    }
                    Section("Original ingredient label") { Text(product.rawIngredientList).textSelection(.enabled) }
                    Section("Ingredient review") { ManualIngredientRows(ingredients: product.ingredients) }
                    Section {
                        Button("Edit product") { showsEdit = true }
                            .accessibilityIdentifier("manual-edit")
                        Button("Delete from this device", role: .destructive) { confirmsDelete = true }
                            .accessibilityIdentifier("manual-delete")
                        if let deleteError { Text(deleteError).foregroundStyle(Color(hex: "#B3302C")) }
                    } footer: {
                        Text("Deleting the device entry keeps any saved Library copy. Use Remove from Library above to remove that copy too.")
                    }
                    .disabled(library.busy)
                }
                .navigationTitle("Manual product")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
                .sheet(isPresented: $showsEdit) { ManualProductEntryView(product: product) }
                .confirmationDialog("Delete this manual product from this device?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                    Button("Delete product", role: .destructive) {
                        do {
                            try routineStore.removeSteps(usingManualProduct: product.id)
                            try store.delete(id: product.id)
                            dismiss()
                        }
                        catch { deleteError = "Could not delete this product. Please try again." }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(deletionMessage(for: product))
                }
            }
        }
        .task(id: auth.apiSessionRevision) { await library.reload() }
    }
}
