//
//  LabelScannerContract.swift
//  Aesthelity
//
//  Single public handoff interface for captured label OCR output (#42).
//

import Combine
import Foundation

/// Where the scanned label image originated.
public enum ScanCaptureSource: String, Codable, Equatable, Sendable {
    case camera
    case photoLibrary
}

/// Canonical on-device OCR output produced by the Scan tab for downstream ingredient matching.
public struct LabelScanOutput: Equatable, Sendable {
    /// Recognized text lines joined in reading order (top-to-bottom, left-to-right).
    public let rawText: String
    /// Individual recognized text lines in reading order.
    public let recognizedLines: [String]
    /// Average Vision recognition confidence across recognized observations (0.0...1.0).
    public let averageConfidence: Float
    /// Whether the image came from live camera capture or the photo library.
    public let source: ScanCaptureSource
    /// Timestamp when OCR completed.
    public let capturedAt: Date

    public init(
        rawText: String,
        recognizedLines: [String],
        averageConfidence: Float,
        source: ScanCaptureSource,
        capturedAt: Date = Date()
    ) {
        self.rawText = rawText
        self.recognizedLines = recognizedLines
        self.averageConfidence = averageConfidence
        self.source = source
        self.capturedAt = capturedAt
    }

    /// Convenience view of candidate ingredient names split via `IngredientLabelParser`.
    /// Downstream matchers can consume either `rawText` or `parsedIngredientCandidates`.
    public var parsedIngredientCandidates: [String] {
        IngredientLabelParser.ingredientNames(in: rawText)
    }
}

/// Errors emitted during camera permission checks, photo capture, or Vision text extraction.
public enum LabelScanError: LocalizedError, Equatable, Sendable {
    case cameraPermissionDenied
    case cameraPermissionRestricted
    case cameraUnavailable
    case captureFailed(String)
    case unreadableImage
    case noTextDetected
    case lowQualityScan

    public var errorDescription: String? {
        switch self {
        case .cameraPermissionDenied:
            return "Camera access is turned off for Aesthelity."
        case .cameraPermissionRestricted:
            return "Camera access is restricted on this device."
        case .cameraUnavailable:
            return "No rear camera is available on this device."
        case .captureFailed(let detail):
            return detail.isEmpty ? "Could not capture a photo of the label." : detail
        case .unreadableImage:
            return "The selected image could not be decoded."
        case .noTextDetected:
            return "No readable text was found on the label."
        case .lowQualityScan:
            return "The captured text was too blurry or incomplete to read."
        }
    }

    /// Actionable guidance shown to the user when a capture or OCR attempt fails.
    public var nextStepDescription: String {
        switch self {
        case .cameraPermissionDenied:
            return "Open Settings to enable Camera access, or upload a label photo from your library."
        case .cameraPermissionRestricted:
            return "Camera access is disabled by device restrictions. Upload a label photo from your library instead."
        case .cameraUnavailable:
            return "Use Upload Image to choose a label photo from your library."
        case .captureFailed:
            return "Hold the bottle steady in bright light and try again, or upload a photo instead."
        case .unreadableImage:
            return "Choose a different photo or take a fresh photo of the ingredient label."
        case .noTextDetected:
            return "Move closer so the ingredient list fills the frame, reduce glare, or upload a clearer photo."
        case .lowQualityScan:
            return "Hold steady in even lighting with the label flat, or upload a sharper photo instead."
        }
    }
}

/// Abstracts on-device OCR extraction for testability.
public protocol LabelTextExtracting: Sendable {
    func extractText(from imageData: Data, source: ScanCaptureSource) async throws -> LabelScanOutput
}

/// Single interface through which downstream ingredient-matching code consumes scanner OCR output.
@MainActor
public protocol LabelScanProviding: AnyObject {
    /// Most recent successful extraction output, if any.
    var latestOutput: LabelScanOutput? { get }
    /// Stream of extraction outputs as new scans succeed or are cleared.
    var outputPublisher: AnyPublisher<LabelScanOutput?, Never> { get }
}

/// Coordinates on-device OCR extraction and publishes `LabelScanOutput` through `LabelScanProviding`.
@MainActor
public final class LabelScannerCoordinator: ObservableObject, LabelScanProviding {
    @Published public private(set) var latestOutput: LabelScanOutput?
    @Published public private(set) var isExtracting: Bool = false
    @Published public private(set) var lastError: LabelScanError?

    public var outputPublisher: AnyPublisher<LabelScanOutput?, Never> {
        $latestOutput.eraseToAnyPublisher()
    }

    /// Optional callback invoked whenever a new scan produces a valid `LabelScanOutput`.
    public var onOutput: ((LabelScanOutput) -> Void)?

    private let extractor: any LabelTextExtracting

    public init(
        extractor: any LabelTextExtracting = VisionLabelTextExtractor(),
        onOutput: ((LabelScanOutput) -> Void)? = nil
    ) {
        self.extractor = extractor
        self.onOutput = onOutput
    }

    /// Runs OCR extraction on captured or uploaded image data and updates `latestOutput` on success.
    @discardableResult
    public func extractLabelText(from imageData: Data, source: ScanCaptureSource) async -> Result<LabelScanOutput, LabelScanError> {
        isExtracting = true
        lastError = nil
        defer { isExtracting = false }

        do {
            let output = try await extractor.extractText(from: imageData, source: source)
            latestOutput = output
            onOutput?(output)
            return .success(output)
        } catch let scanError as LabelScanError {
            lastError = scanError
            return .failure(scanError)
        } catch {
            let mapped = LabelScanError.captureFailed(error.localizedDescription)
            lastError = mapped
            return .failure(mapped)
        }
    }

    public func clearCurrentResult() {
        latestOutput = nil
        lastError = nil
    }
}
