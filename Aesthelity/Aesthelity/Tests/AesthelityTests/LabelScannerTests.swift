//
//  LabelScannerTests.swift
//  AesthelityTests
//
//  Unit tests for camera permission handling, Apple Vision OCR, and LabelScanProviding (#42).
//

import AVFoundation
import Combine
import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import Aesthelity

private final class MockCameraAuthorizer: CameraAuthorizing, @unchecked Sendable {
    var status: CameraPermissionStatus
    var accessResult: Bool
    private(set) var requestCount = 0

    init(status: CameraPermissionStatus, accessResult: Bool = false) {
        self.status = status
        self.accessResult = accessResult
    }

    func authorizationStatus() -> CameraPermissionStatus {
        status
    }

    func requestAccess() async -> Bool {
        requestCount += 1
        status = accessResult ? .authorized : .denied
        return accessResult
    }
}

private final class MockCameraSessionManager: CameraSessionManaging, @unchecked Sendable {
    let previewSession = AVCaptureSession()

    var startupOutcome: CameraSessionStartupOutcome
    var captureResult: Result<Data, Error> = .success(Data([0xFF, 0xD8, 0xFF]))
    private(set) var startCallCount = 0
    private(set) var stopCallCount = 0
    private(set) var barcodeDetectionEnabled = false
    private var barcodeHandler: BarcodeDetectionHandler?
    var supportsBarcodes = true

    private var pendingStartContinuations: [CheckedContinuation<CameraSessionStartupOutcome, Never>] = []
    private var suspendStartup: Bool

    var pendingStartupCount: Int {
        pendingStartContinuations.count
    }

    init(
        startupOutcome: CameraSessionStartupOutcome = .running(hasTorch: true),
        suspendStartup: Bool = false
    ) {
        self.startupOutcome = startupOutcome
        self.suspendStartup = suspendStartup
    }

    func startSession() async -> CameraSessionStartupOutcome {
        startCallCount += 1
        if !suspendStartup {
            return startupOutcome
        }
        return await withCheckedContinuation { continuation in
            pendingStartContinuations.append(continuation)
        }
    }

    func completePendingStartup(at index: Int = 0, with outcome: CameraSessionStartupOutcome) {
        guard pendingStartContinuations.indices.contains(index) else { return }
        let continuation = pendingStartContinuations.remove(at: index)
        if pendingStartContinuations.isEmpty {
            suspendStartup = false
        }
        continuation.resume(returning: outcome)
    }

    func stopSession() {
        stopCallCount += 1
    }

    func setTorch(enabled: Bool) async -> Bool {
        enabled
    }

    func capturePhoto(torchActive: Bool) async throws -> Data {
        try captureResult.get()
    }

    @MainActor
    func setBarcodeDetection(enabled: Bool, handler: BarcodeDetectionHandler?) async -> Bool {
        barcodeDetectionEnabled = enabled
        barcodeHandler = enabled ? handler : nil
        return supportsBarcodes
    }

    @MainActor
    func emitBarcode(_ value: String) {
        barcodeHandler?(value)
    }
}

@MainActor
private final class BarcodeDetectionRecorder {
    var value: String?
}

private struct StubLabelTextExtractor: LabelTextExtracting {
    let result: Result<LabelScanOutput, LabelScanError>

    func extractText(from imageData: Data, source: ScanCaptureSource) async throws -> LabelScanOutput {
        switch result {
        case .success(let output):
            return output
        case .failure(let error):
            throw error
        }
    }
}

@MainActor
struct LabelScannerTests {

    @Test func barcodeModeChangesRecognitionOnTheSameCameraSession() async {
        let authorizer = MockCameraAuthorizer(status: .authorized)
        let sessionManager = MockCameraSessionManager()
        let controller = CameraCaptureController(authorizer: authorizer, sessionManager: sessionManager)
        await controller.startSession()
        let originalPreview = controller.previewSession

        #expect(!ScanMode.ingredients.usesBarcodeRecognition)
        #expect(ScanMode.barcode.usesBarcodeRecognition)
        #expect(await controller.setBarcodeDetectionEnabled(ScanMode.ingredients.usesBarcodeRecognition))
        #expect(!sessionManager.barcodeDetectionEnabled)

        let detected = BarcodeDetectionRecorder()
        #expect(await controller.setBarcodeDetectionEnabled(ScanMode.barcode.usesBarcodeRecognition) { detected.value = $0 })
        #expect(sessionManager.barcodeDetectionEnabled)
        sessionManager.emitBarcode("036000291452")
        #expect(detected.value == "036000291452")
        #expect(controller.previewSession === originalPreview)

        _ = await controller.setBarcodeDetectionEnabled(false)
        #expect(!sessionManager.barcodeDetectionEnabled)
    }

    // MARK: - Camera Permission & Async Startup Flow

    @Test func permissionRequestTransitionsThroughStartingBeforeCameraReady() async throws {
        let authorizer = MockCameraAuthorizer(status: .notDetermined, accessResult: true)
        let sessionManager = MockCameraSessionManager(suspendStartup: true)
        let controller = CameraCaptureController(authorizer: authorizer, sessionManager: sessionManager)

        #expect(controller.permissionStatus == .notDetermined)
        #expect(controller.sessionState == .idle)

        let permissionTask = Task {
            await controller.requestPermissionAndStartIfNeeded()
        }

        // Wait until the controller enters `.starting` and actually suspends inside `sessionManager.startSession()`.
        for _ in 0..<50 where controller.sessionState != .starting || sessionManager.startCallCount == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(controller.permissionStatus == .authorized)
        #expect(controller.sessionState == .starting)
        #expect(controller.isSessionRunning == false)
        #expect(sessionManager.startCallCount == 1)

        // While starting, capture reports starting rather than falsely claiming no hardware.
        await #expect(throws: LabelScanError.captureFailed("Camera is still starting. Hold steady and try again.")) {
            _ = try await controller.capturePhoto()
        }

        sessionManager.completePendingStartup(with: .running(hasTorch: true))
        let resolved = await permissionTask.value

        #expect(resolved == .authorized)
        #expect(controller.sessionState == .running)
        #expect(controller.isSessionRunning == true)
        #expect(controller.isCameraHardwareAvailable == true)
        #expect(controller.hasTorch == true)

        let photoData = try await controller.capturePhoto()
        #expect(!photoData.isEmpty)
    }

    @Test func permissionGrantedReportsUnavailableOnlyAfterStartupFails() async {
        let authorizer = MockCameraAuthorizer(status: .notDetermined, accessResult: true)
        let sessionManager = MockCameraSessionManager(startupOutcome: .unavailable, suspendStartup: false)
        let controller = CameraCaptureController(authorizer: authorizer, sessionManager: sessionManager)

        let resolved = await controller.requestPermissionAndStartIfNeeded()

        #expect(resolved == .authorized)
        #expect(controller.sessionState == .unavailable)
        #expect(controller.isCameraHardwareAvailable == false)
        #expect(controller.isSessionRunning == false)

        await #expect(throws: LabelScanError.cameraUnavailable) {
            _ = try await controller.capturePhoto()
        }
    }

    @Test func permissionRequestTransitionsNotDeterminedToDenied() async {
        let authorizer = MockCameraAuthorizer(status: .notDetermined, accessResult: false)
        let controller = CameraCaptureController(authorizer: authorizer)

        let resolved = await controller.requestPermissionAndStartIfNeeded()
        #expect(resolved == .denied)
        #expect(controller.permissionStatus == .denied)
        #expect(controller.sessionState == .idle)
        #expect(authorizer.requestCount == 1)
    }

    @Test func deniedPermissionThrowsDeniedAndDoesNotReprompt() async {
        let authorizer = MockCameraAuthorizer(status: .denied, accessResult: true)
        let controller = CameraCaptureController(authorizer: authorizer)

        let status = await controller.requestPermissionAndStartIfNeeded()
        #expect(status == .denied)
        #expect(authorizer.requestCount == 0)

        await #expect(throws: LabelScanError.cameraPermissionDenied) {
            _ = try await controller.capturePhoto()
        }
        #expect(!LabelScanError.cameraPermissionDenied.nextStepDescription.isEmpty)
    }

    @Test func restrictedPermissionThrowsRestricted() async {
        let authorizer = MockCameraAuthorizer(status: .restricted)
        let controller = CameraCaptureController(authorizer: authorizer)

        await #expect(throws: LabelScanError.cameraPermissionRestricted) {
            _ = try await controller.capturePhoto()
        }
        #expect(!LabelScanError.cameraPermissionRestricted.nextStepDescription.isEmpty)
    }

    @Test func authorizedWithoutCameraHardwareThrowsCameraUnavailable() async {
        let authorizer = MockCameraAuthorizer(status: .authorized)
        let controller = CameraCaptureController(authorizer: authorizer)

        await controller.startSession()
        #expect(controller.sessionState == .unavailable)

        await #expect(throws: LabelScanError.cameraUnavailable) {
            _ = try await controller.capturePhoto()
        }
    }

    @Test func cancelledOldStartupDoesNotClobberRestartedCameraSession() async throws {
        let authorizer = MockCameraAuthorizer(status: .authorized)
        let sessionManager = MockCameraSessionManager(suspendStartup: true)
        let controller = CameraCaptureController(authorizer: authorizer, sessionManager: sessionManager)

        // 1. Start attempt A and wait until it suspends inside session startup.
        let firstStart = Task {
            await controller.startSession()
        }
        for _ in 0..<50 where sessionManager.startCallCount < 1 || sessionManager.pendingStartupCount < 1 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.sessionState == .starting)

        // 2. Stop before attempt A completes, then immediately start attempt B.
        controller.stopSession()
        #expect(controller.sessionState == .idle)

        let secondStart = Task {
            await controller.startSession()
        }
        for _ in 0..<50 where sessionManager.startCallCount < 2 || sessionManager.pendingStartupCount < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.sessionState == .starting)
        #expect(sessionManager.startCallCount == 2)

        // 3. Complete the cancelled old attempt (index 0) first — it must not reset state or clear activeStartTask.
        sessionManager.completePendingStartup(at: 0, with: .unavailable)
        await firstStart.value

        #expect(controller.sessionState == .starting)
        #expect(controller.isSessionRunning == false)

        // A coalesced startSession() while attempt B is still pending must await attempt B, not launch a 3rd call.
        let coalescedStart = Task {
            await controller.startSession()
        }
        try await Task.sleep(for: .milliseconds(10))
        #expect(sessionManager.startCallCount == 2)

        // 4. Complete attempt B (now at index 0 after removing index 0 above) with `.running`.
        sessionManager.completePendingStartup(at: 0, with: .running(hasTorch: true))
        await secondStart.value
        await coalescedStart.value

        #expect(controller.sessionState == .running)
        #expect(controller.isSessionRunning == true)
        #expect(controller.isCameraHardwareAvailable == true)
        #expect(controller.hasTorch == true)
    }

    // MARK: - Reading Order, Ingredient Section Extraction & Quality Validation

    @Test func orderObservationsSortsTopToBottomAndLeftToRight() {
        let observations: [VisionLabelTextExtractor.RecognizedObservation] = [
            .init(text: "Glycerin,", confidence: 0.95, boundingBox: CGRect(x: 0.55, y: 0.72, width: 0.30, height: 0.06)),
            .init(text: "Niacinamide", confidence: 0.94, boundingBox: CGRect(x: 0.10, y: 0.50, width: 0.40, height: 0.06)),
            .init(text: "Ingredients: Water,", confidence: 0.98, boundingBox: CGRect(x: 0.10, y: 0.72, width: 0.40, height: 0.06)),
        ]

        let lines = VisionLabelTextExtractor.orderObservationsIntoLines(observations)
        #expect(lines == [
            "Ingredients: Water, Glycerin,",
            "Niacinamide"
        ])
    }

    @Test func fullLabelWithDirectionsAndWarningsExcludesNonIngredientTextFromCandidates() async throws {
        let labelText = """
        CeraVe
        Foaming Facial Cleanser
        Directions: Wet skin with lukewarm water, massage gently, and rinse.
        Ingredients: Water, Glycerin, Niacinamide, Ceramide NP
        Warnings: For external use only. Avoid contact with eyes.
        """
        let imageData = try Self.renderLabelImage(text: labelText, size: CGSize(width: 1100, height: 560))
        let extractor = VisionLabelTextExtractor()

        let output = try await extractor.extractText(from: imageData, source: .photoLibrary)

        #expect(output.rawText.localizedCaseInsensitiveContains("Directions"))
        #expect(output.rawText.localizedCaseInsensitiveContains("Warnings"))
        #expect(!output.recognizedLines.isEmpty)
        #expect(output.hasIdentifiedIngredients)
        #expect(output.parsedIngredientCandidates == ["Water", "Glycerin", "Niacinamide", "Ceramide NP"])
    }

    @Test func drugFactsAndSameLineTrailingSectionsExtractOnlyIngredients() {
        let otcText = """
        Active Ingredients: Zinc Oxide 15%
        Purpose: Sunscreen
        Uses: Helps prevent sunburn.
        Warnings: For external use only.
        Directions: Apply liberally 15 minutes before sun exposure.
        Inactive Ingredients: Water, Glycerin, Dimethicone
        """
        let otcOutput = LabelScanOutput(
            rawText: otcText,
            recognizedLines: otcText.components(separatedBy: .newlines),
            averageConfidence: 0.95,
            source: .camera
        )
        #expect(otcOutput.parsedIngredientCandidates == ["Zinc Oxide", "Water", "Glycerin", "Dimethicone"])

        let inlineTrailing = "Ingredients: Water, Glycerin, Niacinamide. Directions: Apply daily."
        let inlineOutput = LabelScanOutput(
            rawText: inlineTrailing,
            recognizedLines: [inlineTrailing],
            averageConfidence: 0.95,
            source: .camera
        )
        #expect(inlineOutput.parsedIngredientCandidates == ["Water", "Glycerin", "Niacinamide"])

        let standaloneHeading = """
        Ingredients
        Water, Glycerin, Niacinamide
        """
        let standaloneOutput = LabelScanOutput(
            rawText: standaloneHeading,
            recognizedLines: standaloneHeading.components(separatedBy: .newlines),
            averageConfidence: 0.95,
            source: .camera
        )
        #expect(standaloneOutput.parsedIngredientCandidates == ["Water", "Glycerin", "Niacinamide"])
    }

    @Test func scannerRejectsCountryRegulatoryAndBarcodeTextAfterIngredients() {
        let label = """
        Ingredients: Water, Glycerin, Niacinamide
        Regulatory Information: FDA registered
        Country of Origin: France
        Barcode: 0123456789012
        """
        let output = LabelScanOutput(
            rawText: label,
            recognizedLines: label.components(separatedBy: .newlines),
            averageConfidence: 0.95,
            source: .camera
        )
        #expect(output.parsedIngredientCandidates == ["Water", "Glycerin", "Niacinamide"])

        let tailNoise = LabelScanOutput(
            rawText: "Ingredients: Water, Glycerin",
            recognizedLines: ["Ingredients: Water, Glycerin"],
            ingredientSectionText: "Water, Regulatory Information: FDA registered, Country of Origin: France, 0123456789012, FDA",
            averageConfidence: 0.95,
            source: .camera
        )
        #expect(tailNoise.parsedIngredientCandidates == ["Water"])
    }

    @Test(arguments: [
        "Questions or comments? JERGENS is a trademark of Kao Corp",
        "Jergens Skincare Experts lions or comments? Corp",
    ]) func scannerStopsBeforeCompanyFooterMergedWithFinalIngredient(_ footer: String) {
        let label = "Ingredients: WATER, GLYCERIN, PHENOXYETHANOL,\nLINALOOL \(footer)\nUnrelated footer text"
        let output = LabelScanOutput(
            rawText: label,
            recognizedLines: label.components(separatedBy: .newlines),
            averageConfidence: 0.95,
            source: .camera
        )
        #expect(output.parsedIngredientCandidates == ["WATER", "GLYCERIN", "PHENOXYETHANOL", "LINALOOL"])
        #expect(output.ingredientSectionText?.hasSuffix("LINALOOL") == true)
    }

    @Test func scannerKeepsMixedCaseAndUnfamiliarIngredientsWithoutFooterEvidence() {
        let label = "Ingredients: WATER, GLYCERIN,\nCamellia Sinensis Leaf Extract, Novel Botanical Extract, CI 77891"
        let output = LabelScanOutput(rawText: label, recognizedLines: [label], averageConfidence: 0.95, source: .camera)
        #expect(output.parsedIngredientCandidates == ["WATER", "GLYCERIN", "Camellia Sinensis Leaf Extract", "Novel Botanical Extract", "CI 77891"])
        #expect(!VisionLabelTextExtractor.isIngredientCandidate("LINALOOL Jergens Skincare Experts lions or comments? Corp"))
        let ambiguousLabel = "Ingredients: WATER, GLYCERIN, LINALOOL JERGENS SKINCARE EXPERTS"
        let ambiguous = LabelScanOutput(rawText: ambiguousLabel, recognizedLines: [ambiguousLabel], averageConfidence: 0.95, source: .camera)
        #expect(ambiguous.parsedIngredientCandidates == ["WATER", "GLYCERIN"])
    }

    @Test func dashDelimitedIngredientHeadingsStripSubheadingsBeforeMatching() {
        let dashLabel = """
        Active Ingredients - Zinc Oxide 15%
        Uses - Helps prevent sunburn.
        Inactive Ingredients — Water, Glycerin, Dimethicone
        May Contain (+/-) – CI 77891
        """
        let output = LabelScanOutput(
            rawText: dashLabel,
            recognizedLines: dashLabel.components(separatedBy: .newlines),
            averageConfidence: 0.95,
            source: .camera
        )

        #expect(output.parsedIngredientCandidates == ["Zinc Oxide", "Water", "Glycerin", "Dimethicone", "CI 77891"])
    }

    @Test func smallStackedRowsAndVerticalBarcodeStaySeparate() {
        let observations: [VisionLabelTextExtractor.RecognizedObservation] = [
            .init(text: "Ingredients: Water, Glycerin,", confidence: 0.95, boundingBox: CGRect(x: 0.36, y: 0.44, width: 0.29, height: 0.012)),
            .init(text: "Disodium Cocoyl", confidence: 0.95, boundingBox: CGRect(x: 0.36, y: 0.431, width: 0.20, height: 0.015)),
            .init(text: "Glutamate, Benzoic Acid", confidence: 0.95, boundingBox: CGRect(x: 0.36, y: 0.422, width: 0.20, height: 0.015)),
            .init(text: "63467", confidence: 0.95, boundingBox: CGRect(x: 0.64, y: 0.41, width: 0.015, height: 0.04)),
            .init(text: "KEEP UPRIGHT", confidence: 0.95, boundingBox: CGRect(x: 0.36, y: 0.40, width: 0.10, height: 0.015)),
        ]
        let output = try? VisionLabelTextExtractor.buildOutput(from: observations, source: .camera)
        #expect(output?.parsedIngredientCandidates == ["Water", "Glycerin", "Disodium Cocoyl Glutamate", "Benzoic Acid"])
        #expect(output?.rawText.hasSuffix("63467") == true)
    }

    @Test func periodMisreadAsCommaPreservesIndividualIngredients() {
        let label = "Ingredients: WATER, GLYCERIN. CERAMIDE NP. CERAMIDE AP. BENZOIC ACID"
        let output = LabelScanOutput(rawText: label, recognizedLines: [label], averageConfidence: 0.95, source: .camera)
        #expect(output.parsedIngredientCandidates == ["WATER", "GLYCERIN", "CERAMIDE NP", "CERAMIDE AP", "BENZOIC ACID"])
        #expect(LabelScanOutput.joiningWrappedLines(in: "Aloe barbadensis Mill. Leaf Extract") == "Aloe barbadensis Mill. Leaf Extract")
    }

    @Test func numberedIngredientHeadingExcludesBottleCopyAndFormulaCode() {
        let label = """
        CeraVe Balancing Air Foam Cleanser
        Developed with dermatologists, this advanced formula gently cleanses, hydrates and controls oil without disrupting the skin barrier.
        Directions: Massage cleanser into wet skin. Rinse.
        2051687 22 - INGREDIENTS: AQUA/WATER/EAU, GLYCERIN,
        SODIUM CHLORIDE, GLYCOLIPIDS, DISODIUM COCOYL
        GLUTAMATE, SODIUM METHYL COCOYL TAURATE,
        NIACINAMIDE, BENZOIC ACID (CODE F.I.L. N70055245/1)
        606000 634671 WHILE PUMPING KEEP UPRIGHT
        L'Oréal USA S/D, Inc, Dist. Made in USA
        """
        let output = LabelScanOutput(rawText: label, recognizedLines: label.components(separatedBy: .newlines), averageConfidence: 0.95, source: .camera)
        #expect(output.parsedIngredientCandidates == ["AQUA/WATER/EAU", "GLYCERIN", "SODIUM CHLORIDE", "GLYCOLIPIDS", "DISODIUM COCOYL GLUTAMATE", "SODIUM METHYL COCOYL TAURATE", "NIACINAMIDE", "BENZOIC ACID"])
    }

    @Test func missedHeadingDoesNotTurnBottleMarketingIntoIngredients() {
        let label = """
        Developed with dermatologists, this advanced formula gently cleanses,
        hydrates and controls oil without disrupting the skin barrier.
        2051687 22 - AQUA/WATER/EAU, GLYCERIN, SODIUM CHLORIDE,
        GLYCOLIPIDS, NIACINAMIDE, BENZOIC ACID
        """
        #expect(VisionLabelTextExtractor.extractIngredientSection(from: label) == nil)
        let crop = "Aqua, Glycerin, Sodium Chloride, Disodium Cocoyl Glutamate"
        #expect(VisionLabelTextExtractor.extractIngredientSection(from: crop) == crop)
    }

    @Test func inlineFormulaAndHandlingTextDoNotJoinFinalIngredient() {
        for footer in ["(CODE F.I.L. N70055245/1)", "606000 634671 WHILE PUMPING", "KEEP UPRIGHT WHILE PUMPING"] {
            let label = "Ingredients: Water, Glycerin, Niacinamide, Benzoic Acid \(footer)"
            let output = LabelScanOutput(rawText: label, recognizedLines: [label], averageConfidence: 0.95, source: .camera)
            #expect(output.parsedIngredientCandidates == ["Water", "Glycerin", "Niacinamide", "Benzoic Acid"])
        }
    }

    @Test func marketingOnlyScanEmitsNoCandidatesAndTriggersRetryFlow() async throws {
        let marketingText = """
        Ingredients you can trust
        Clean beauty for daily hydration
        Dermatologist tested
        """
        let imageData = try Self.renderLabelImage(text: marketingText, size: CGSize(width: 1000, height: 480))
        var emittedOutputs: [LabelScanOutput] = []
        let coordinator = LabelScannerCoordinator(
            extractor: VisionLabelTextExtractor(),
            onOutput: { emittedOutputs.append($0) }
        )

        var publishedOutputs: [LabelScanOutput?] = []
        let cancellable = coordinator.outputPublisher.sink { publishedOutputs.append($0) }
        defer { cancellable.cancel() }

        let result = await coordinator.extractLabelText(from: imageData, source: .camera)

        switch result {
        case .success:
            Issue.record("Expected marketing copy without an ingredient section not to succeed.")
        case .failure(let error):
            guard case .noIngredientsDetected(let rawText) = error else {
                Issue.record("Expected noIngredientsDetected, got \(error)")
                return
            }
            #expect(rawText.localizedCaseInsensitiveContains("Ingredients you can trust"))
        }

        #expect(emittedOutputs.isEmpty)
        #expect(coordinator.latestOutput == nil)
        #expect(publishedOutputs == [nil])
        #expect(coordinator.lastReviewOutput?.rawText.localizedCaseInsensitiveContains("Ingredients you can trust") == true)
        #expect(coordinator.lastReviewOutput?.parsedIngredientCandidates.isEmpty == true)
    }

    @Test func frontOnlyBottlePhotoProducesReviewTextAndEmitsNoCandidates() async throws {
        let frontLabel = """
        The Ordinary
        Niacinamide 10% + Zinc 1%
        High-Strength Blemish Formula
        30 mL / 1 fl. oz.
        """
        let imageData = try Self.renderLabelImage(text: frontLabel, size: CGSize(width: 1000, height: 500))
        var emittedOutputs: [LabelScanOutput] = []
        let coordinator = LabelScannerCoordinator(
            extractor: VisionLabelTextExtractor(),
            onOutput: { emittedOutputs.append($0) }
        )

        var publishedOutputs: [LabelScanOutput?] = []
        let cancellable = coordinator.outputPublisher.sink { publishedOutputs.append($0) }
        defer { cancellable.cancel() }

        let result = await coordinator.extractLabelText(from: imageData, source: .photoLibrary)

        switch result {
        case .success:
            Issue.record("Expected front-only label photo to fail ingredient detection.")
        case .failure(let error):
            guard case .noIngredientsDetected(let rawText) = error else {
                Issue.record("Expected noIngredientsDetected, got \(error)")
                return
            }
            #expect(rawText.localizedCaseInsensitiveContains("The Ordinary"))
            #expect(rawText.localizedCaseInsensitiveContains("Niacinamide"))
        }

        #expect(emittedOutputs.isEmpty)
        #expect(coordinator.latestOutput == nil)
        #expect(publishedOutputs == [nil])
        #expect(coordinator.lastReviewOutput != nil)
        #expect(coordinator.lastReviewOutput?.parsedIngredientCandidates.isEmpty == true)
    }

    @Test func buildOutputRejectsEmptyAndLowQualityScans() throws {
        #expect(throws: LabelScanError.noTextDetected) {
            _ = try VisionLabelTextExtractor.buildOutput(from: [], source: .camera)
        }

        #expect(throws: LabelScanError.lowQualityScan) {
            _ = try VisionLabelTextExtractor.buildOutput(
                from: [.init(text: "12 . - !", confidence: 0.9, boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.3, height: 0.1))],
                source: .camera
            )
        }

        #expect(throws: LabelScanError.lowQualityScan) {
            _ = try VisionLabelTextExtractor.buildOutput(
                from: [.init(text: "Water, Glycerin", confidence: 0.15, boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.5, height: 0.1))],
                source: .camera
            )
        }
    }

    // MARK: - On-Device Vision OCR

    @Test func visionExtractsIngredientTextFromRenderedLabelImage() async throws {
        let imageData = try Self.renderLabelImage(text: "Ingredients:\nWater, Glycerin,\nNiacinamide, Zinc PCA")
        let extractor = VisionLabelTextExtractor()

        let output = try await extractor.extractText(from: imageData, source: .photoLibrary)

        #expect(output.source == .photoLibrary)
        #expect(!output.recognizedLines.isEmpty)
        #expect(output.rawText.localizedCaseInsensitiveContains("Water"))
        #expect(output.rawText.localizedCaseInsensitiveContains("Glycerin"))
        #expect(output.rawText.localizedCaseInsensitiveContains("Niacinamide"))
        let candidates = output.parsedIngredientCandidates
        #expect(candidates.contains { $0.localizedCaseInsensitiveContains("Water") })
        #expect(candidates.contains { $0.localizedCaseInsensitiveContains("Niacinamide") })
    }

    @Test func visionThrowsNoTextDetectedForBlankImage() async throws {
        let blankData = try Self.renderLabelImage(text: "")
        let extractor = VisionLabelTextExtractor()

        await #expect(throws: LabelScanError.noTextDetected) {
            _ = try await extractor.extractText(from: blankData, source: .camera)
        }
    }

    @Test func visionThrowsUnreadableImageForCorruptData() async {
        let extractor = VisionLabelTextExtractor()

        await #expect(throws: LabelScanError.unreadableImage) {
            _ = try await extractor.extractText(from: Data([0x00, 0x01, 0x02]), source: .photoLibrary)
        }
    }

    // MARK: - Single Output Interface (LabelScanProviding)

    @Test func coordinatorPublishesOutputThroughSingleInterface() async {
        let expected = LabelScanOutput(
            rawText: "Ingredients: Water, Glycerin, Niacinamide",
            recognizedLines: ["Ingredients: Water, Glycerin, Niacinamide"],
            averageConfidence: 0.96,
            source: .camera
        )
        var callbackOutput: LabelScanOutput?
        let coordinator = LabelScannerCoordinator(
            extractor: StubLabelTextExtractor(result: .success(expected)),
            onOutput: { callbackOutput = $0 }
        )

        let provider: any LabelScanProviding = coordinator
        var publishedValues: [LabelScanOutput?] = []
        let cancellable = provider.outputPublisher.sink { publishedValues.append($0) }
        defer { cancellable.cancel() }

        let result = await coordinator.extractLabelText(from: Data([0x01]), source: .camera)

        #expect(result == .success(expected))
        #expect(provider.latestOutput == expected)
        #expect(callbackOutput == expected)
        #expect(publishedValues.last == expected)
        #expect(expected.parsedIngredientCandidates == ["Water", "Glycerin", "Niacinamide"])

        coordinator.clearCurrentResult()
        #expect(provider.latestOutput == nil)
    }

    @Test func coordinatorSurfacesUnreadableErrorWithoutOverwritingPreviousOutput() async {
        let coordinator = LabelScannerCoordinator(
            extractor: StubLabelTextExtractor(result: .failure(.noTextDetected))
        )

        let result = await coordinator.extractLabelText(from: Data([0x01]), source: .photoLibrary)

        #expect(result == .failure(.noTextDetected))
        #expect(coordinator.latestOutput == nil)
        #expect(coordinator.lastError == .noTextDetected)
    }

    // MARK: - Helpers

    private static func renderLabelImage(
        text: String,
        size: CGSize = CGSize(width: 900, height: 420)
    ) throws -> Data {
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))

            if !text.isEmpty {
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = 12
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 36, weight: .medium),
                    .foregroundColor: UIColor.black,
                    .paragraphStyle: paragraph
                ]
                NSString(string: text).draw(
                    in: CGRect(x: 40, y: 40, width: size.width - 80, height: size.height - 80),
                    withAttributes: attributes
                )
            }
        }
        guard let pngData = image.pngData() else {
            throw LabelScanError.unreadableImage
        }
        return pngData
    }
}
