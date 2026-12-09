import SwiftUI
import UIKit

enum BarcodeEntry {
    case camera, manual
}

struct BarcodeScanView: View {
    @ObservedObject private var auth = FirebaseAuthService.shared
    @StateObject private var attempt = BarcodeLookupAttempt()
    @State private var code = ""
    @State private var isSaving = false
    @State private var isSaved = false
    @State private var saveMessage: String?
    @State var entry: BarcodeEntry

    let onScanIngredients: () -> Void
    let onEnterProduct: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Button("Scan Ingredients", systemImage: "chevron.left", action: onScanIngredients)
                    .accessibilityIdentifier("barcode.scanIngredients")
                Text(entry == .camera ? "Scan Barcode" : "Enter Barcode")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)

                switch attempt.state {
                case .ready:
                    if entry == .camera {
                        LiveBarcodeCamera(onBarcode: attempt.submit)
                        Button("Enter Barcode") { changeEntry(to: .manual) }
                    } else {
                        manualEntry
                    }
                case .lookingUp:
                    ProgressView("Looking up barcode…")
                case .invalid:
                    notice("Invalid barcode", "Check the digits printed under the barcode and try again.")
                case .unavailable(let message):
                    notice("Lookup unavailable", message)
                case .result(.missing):
                    notice("Product not found", "Scan the ingredient label or add this product manually.")
                case .result(.ambiguous):
                    notice("Multiple catalog matches", "Scan the ingredient label or add this product manually to identify the correct one.")
                case .result(.product(let product)):
                    review(product)
                }

                if attempt.state != .ready && attempt.state != .lookingUp {
                    Button(entry == .camera ? "Scan Again" : "Try Again") { changeEntry(to: entry) }
                    if entry == .camera {
                        Button("Enter Barcode") { changeEntry(to: .manual) }
                    }
                }
                if attempt.state != .lookingUp {
                    Button("Add Product Manually", action: onEnterProduct)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .disabled(isSaving)
        .onDisappear { attempt.reset() }
        .onChange(of: auth.apiSessionRevision) { _, _ in changeEntry(to: entry) }
    }

    private var manualEntry: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Enter the digits printed under the barcode.")
            TextField("Barcode digits", text: $code)
                .keyboardType(.numberPad)
                .textContentType(nil)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("barcode.digits")
            BrandPillButton("Look Up Barcode") { attempt.submit(code) }
                .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("barcode.lookup")
            Button("Scan Barcode") { changeEntry(to: .camera) }
        }
    }

    private func notice(_ title: String, _ message: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("barcode.result")
            Text(message).foregroundStyle(AppTheme.Semantic.inkSecondary)
        }
    }

    private func review(_ product: DemoProduct) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Confirm the product on your package.")
                .font(.headline)
            Text(product.name)
                .font(.title2.bold())
                .accessibilityIdentifier("barcode.productName")
            Text(product.brand)
                .foregroundStyle(AppTheme.Semantic.inkSecondary)

            switch product.ingredientListStatus {
            case .complete:
                Text("The catalog has a reviewed ingredient list. Compare it with your package.")
            case .partial, .unavailable:
                notice("Incomplete ingredient coverage", "Scan the ingredient label to review the list on your package.")
                Button("Scan Ingredients", systemImage: "text.viewfinder", action: onScanIngredients)
                    .accessibilityIdentifier("barcode.scanIngredientsFromResult")
            }

            if !product.ingredients.isEmpty {
                DisclosureGroup("Catalog ingredients") {
                    Text(product.ingredients.joined(separator: ", "))
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            BrandPillButton(saveButtonTitle) {
                guard !isSaving else { return }
                isSaving = true
                saveMessage = nil
                let session = auth.apiSessionRevision
                Task {
                    defer { isSaving = false }
                    do {
                        try await AccountDataAPI.configured().createLibraryProduct(ProductDetailItem(demoProduct: product))
                        if auth.apiSessionRevision == session { isSaved = true }
                    } catch APIClientError.alreadySaved {
                        guard auth.apiSessionRevision == session else { return }
                        isSaved = true
                        saveMessage = "This product is already in your Library."
                    } catch is CancellationError {
                        // The API invalidates a save when the session changes.
                    } catch {
                        if auth.apiSessionRevision == session { saveMessage = error.localizedDescription }
                    }
                }
            }
            .disabled(isSaving || isSaved)
            .accessibilityIdentifier("barcode.save")
            if let saveMessage { Text(saveMessage).font(.footnote) }
        }
    }

    private var saveButtonTitle: String {
        if isSaving { return "Saving…" }
        return isSaved ? "Saved to Library" : "Save Product"
    }

    private func changeEntry(to next: BarcodeEntry) {
        entry = next
        saveMessage = nil
        isSaved = false
        attempt.reset()
    }
}

private struct LiveBarcodeCamera: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var camera: CameraCaptureController

    init(onBarcode: @escaping @MainActor (String) -> Bool) {
        _camera = StateObject(wrappedValue: CameraCaptureController(onBarcode: onBarcode))
    }

    var body: some View {
        #if targetEnvironment(simulator)
        Text("Camera unavailable on the simulator. Enter the barcode digits.")
        #else
        Group {
            switch camera.permissionStatus {
            case .denied:
                Text("Camera permission denied. Enable access in Settings or enter the barcode digits.")
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            case .restricted:
                Text("Camera access is restricted. Enter the barcode digits.")
            case .notDetermined, .authorized:
                if camera.sessionState == .unavailable {
                    Text("Camera unavailable. Enter the barcode digits.")
                } else if camera.isSessionRunning {
                    Text("Center the barcode in the camera.")
                    CameraPreviewView(session: camera.previewSession)
                        .frame(height: 230)
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                        .accessibilityHidden(true)
                } else {
                    ProgressView("Starting camera…")
                }
            }
        }
        .task(id: scenePhase == .background) {
            guard scenePhase != .background else {
                camera.stopSession()
                return
            }
            guard !Task.isCancelled else { return }
            await camera.requestPermissionAndStartIfNeeded()
        }
        .onDisappear { camera.stopSession() }
        #endif
    }
}
