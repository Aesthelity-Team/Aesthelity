//
//  LabelScannerTests.swift
//  AesthelityTests
//
//  Unit tests for camera permission handling, Apple Vision OCR, and LabelScanProviding (#42).
//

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

    // MARK: - Camera Permission Handling

    @Test func permissionRequestTransitionsNotDeterminedToAuthorized() async {
        let authorizer = MockCameraAuthorizer(status: .notDetermined, accessResult: true)
        let controller = CameraCaptureController(authorizer: authorizer)

        #expect(controller.permissionStatus == .notDetermined)
        let resolved = await controller.requestPermissionAndStartIfNeeded()
        #expect(resolved == .authorized)
        #expect(controller.permissionStatus == .authorized)
        #expect(authorizer.requestCount == 1)
    }

    @Test func permissionRequestTransitionsNotDeterminedToDenied() async {
        let authorizer = MockCameraAuthorizer(status: .notDetermined, accessResult: false)
        let controller = CameraCaptureController(authorizer: authorizer)

        let resolved = await controller.requestPermissionAndStartIfNeeded()
        #expect(resolved == .denied)
        #expect(controller.permissionStatus == .denied)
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

        await #expect(throws: LabelScanError.cameraUnavailable) {
            _ = try await controller.capturePhoto()
        }
    }

    // MARK: - Reading Order & Quality Validation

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

    private static func renderLabelImage(text: String) throws -> Data {
        let size = CGSize(width: 900, height: 420)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))

            if !text.isEmpty {
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = 12
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 38, weight: .medium),
                    .foregroundColor: UIColor.black,
                    .paragraphStyle: paragraph
                ]
                NSString(string: text).draw(
                    in: CGRect(x: 40, y: 50, width: size.width - 80, height: size.height - 100),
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
