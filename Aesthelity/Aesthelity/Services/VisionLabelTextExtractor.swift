//
//  VisionLabelTextExtractor.swift
//  Aesthelity
//
//  On-device Apple Vision text recognition and readability validation for label scans (#42).
//

import CoreGraphics
import Foundation
import ImageIO
import UIKit
import Vision

/// Performs on-device OCR on captured or uploaded product label photos using Apple Vision.
public struct VisionLabelTextExtractor: LabelTextExtracting {
    public struct RecognizedObservation: Equatable, Sendable {
        public let text: String
        public let confidence: Float
        /// Normalized Vision bounding box (origin at bottom-left, values in 0...1).
        public let boundingBox: CGRect

        public init(text: String, confidence: Float, boundingBox: CGRect) {
            self.text = text
            self.confidence = confidence
            self.boundingBox = boundingBox
        }
    }

    public init() {}

    public func extractText(from imageData: Data, source: ScanCaptureSource) async throws -> LabelScanOutput {
        guard let image = UIImage(data: imageData), let cgImage = image.cgImage else {
            throw LabelScanError.unreadableImage
        }

        let orientation = CGImagePropertyOrientation(image.imageOrientation)
        let observations = try await recognizeTextObservations(cgImage: cgImage, orientation: orientation)
        return try Self.buildOutput(from: observations, source: source)
    }

    /// Runs `VNRecognizeTextRequest` off the main actor.
    private func recognizeTextObservations(
        cgImage: CGImage,
        orientation: CGImagePropertyOrientation
    ) async throws -> [RecognizedObservation] {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["en-US"]

            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
            do {
                try handler.perform([request])
            } catch {
                throw LabelScanError.captureFailed("Could not analyze image text: \(error.localizedDescription)")
            }

            let results = request.results ?? []
            return results.compactMap { observation in
                guard let candidate = observation.topCandidates(1).first else { return nil }
                let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                return RecognizedObservation(
                    text: trimmed,
                    confidence: candidate.confidence,
                    boundingBox: observation.boundingBox
                )
            }
        }.value
    }

    // MARK: - Reading Order & Quality Validation

    /// Validates recognized Vision observations and produces a `LabelScanOutput` in reading order.
    public static func buildOutput(
        from observations: [RecognizedObservation],
        source: ScanCaptureSource,
        capturedAt: Date = Date()
    ) throws -> LabelScanOutput {
        let nonEmpty = observations.compactMap { observation -> RecognizedObservation? in
            let trimmed = observation.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return RecognizedObservation(
                text: trimmed,
                confidence: observation.confidence,
                boundingBox: observation.boundingBox
            )
        }

        guard !nonEmpty.isEmpty else {
            throw LabelScanError.noTextDetected
        }

        let orderedLines = orderObservationsIntoLines(nonEmpty)
        let rawText = orderedLines.joined(separator: "\n")

        let letterCount = rawText.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        let wordsWithLetters = rawText
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { word in
                word.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count >= 2
            }

        let totalConfidence = nonEmpty.reduce(Float(0)) { $0 + $1.confidence }
        let averageConfidence = totalConfidence / Float(nonEmpty.count)

        guard letterCount >= 3, !wordsWithLetters.isEmpty else {
            throw LabelScanError.lowQualityScan
        }

        if averageConfidence < 0.25 || (averageConfidence < 0.35 && letterCount < 12) {
            throw LabelScanError.lowQualityScan
        }

        return LabelScanOutput(
            rawText: rawText,
            recognizedLines: orderedLines,
            averageConfidence: averageConfidence,
            source: source,
            capturedAt: capturedAt
        )
    }

    /// Groups observations that share a horizontal band (in Vision's bottom-left coordinates)
    /// and sorts top-to-bottom, then left-to-right within each visual line.
    public static func orderObservationsIntoLines(_ observations: [RecognizedObservation]) -> [String] {
        guard !observations.isEmpty else { return [] }

        // Sort top-to-bottom first (larger midY is higher in the image).
        let topToBottom = observations.sorted { lhs, rhs in
            if abs(lhs.boundingBox.midY - rhs.boundingBox.midY) > 0.0001 {
                return lhs.boundingBox.midY > rhs.boundingBox.midY
            }
            return lhs.boundingBox.minX < rhs.boundingBox.minX
        }

        var rows: [[RecognizedObservation]] = []
        for item in topToBottom {
            if var lastRow = rows.last, let anchor = lastRow.first {
                let tolerance = max(min(anchor.boundingBox.height, item.boundingBox.height) * 0.55, 0.015)
                if abs(anchor.boundingBox.midY - item.boundingBox.midY) <= tolerance {
                    lastRow.append(item)
                    rows[rows.count - 1] = lastRow
                    continue
                }
            }
            rows.append([item])
        }

        return rows.map { row in
            row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
                .map(\.text)
                .joined(separator: " ")
        }
    }
}

private extension CGImagePropertyOrientation {
    init(_ uiOrientation: UIImage.Orientation) {
        switch uiOrientation {
        case .up: self = .up
        case .upMirrored: self = .upMirrored
        case .down: self = .down
        case .downMirrored: self = .downMirrored
        case .left: self = .left
        case .leftMirrored: self = .leftMirrored
        case .right: self = .right
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}
