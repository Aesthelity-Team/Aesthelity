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

        let ingredientSection = Self.extractIngredientSection(from: rawText)

        return LabelScanOutput(
            rawText: rawText,
            recognizedLines: orderedLines,
            ingredientSectionText: ingredientSection,
            averageConfidence: averageConfidence,
            source: source,
            capturedAt: capturedAt
        )
    }

    // MARK: - Ingredient Section Extraction

    private static let ingredientHeadingPatterns: [String] = [
        // Formula numbers and other OCR text can precede the printed heading.
        // Inline headings require a colon so marketing prose is not a list start.
        #"\b(?:(?:active|inactive|other)\s+)?ingredients?(?:\s+list)?(?:\s*\([^)]*\))?\s*:\s*"#,
        #"^(?:(?:active|inactive|other)\s+)?ingredients?(?:\s+list)?(?:\s*\([^)]*\))?\s*(?:[:\-—–]\s*|\s*$)"#,
        #"^may\s+contain(?:\s*(?:\(\s*\+\s*/\s*-\s*\)|\[\s*\+\s*/\s*-\s*\]))?\s*(?:[:\-—–]\s*|\s*$)"#
    ]

    private static let nonIngredientHeadingPattern: String =
        #"^(?:directions?|how\s+to\s+use|suggested\s+use|to\s+use|usage|uses|purpose|application|warnings?|cautions?|precautions?|safety|sunburn\s+alert|keep\s+out\s+of\s+reach(?:\s+of\s+children)?|for\s+external\s+use\s+only|questions?(?:\s+or\s+comments?)?|distributed\s+by|dist\.?\s+by|manufactured\s+(?:by|for|in)|made\s+in|product\s+of|country\s+of\s+(?:origin|manufacture)|origin|imported\s+by|responsible\s+person|address|regulatory(?:\s+(?:information|data))?|barcode|bar\s*code|(?:ean|upc|gtin|sku)(?:\s+(?:code|no\.?|number))?|(?:lot|batch)(?:\s+(?:no\.?|number|code))?|(?:mfg|exp|expiry|expiration|best\s+before|use\s+before)\b|pao|period\s+after\s+opening|(?:fda|ce|ukca|eac)\b|recycl(?:e|ing)|store\s+at|storage|net\s+wt\.?)\b\??\s*(?::|-|—)?\s*"#

    private static let inlineTrailingNonIngredientPattern: String =
        #"(?:^|(?<=[.!?\s]))(?:directions?|how\s+to\s+use|suggested\s+use|warnings?|cautions?|precautions?|sunburn\s+alert|for\s+external\s+use\s+only|keep\s+out\s+of\s+reach\s+of\s+children|questions?(?:\s+or\s+comments?)?|distributed\s+by|dist\.?\s+by|manufactured\s+(?:by|for|in)|made\s+in|product\s+of|country\s+of\s+(?:origin|manufacture)|regulatory(?:\s+(?:information|data))?|barcode|bar\s*code|(?:ean|upc|gtin|sku)(?:\s+(?:code|no\.?|number))?|(?:lot|batch)(?:\s+(?:no\.?|number|code))?|(?:mfg|exp|expiry|expiration|best\s+before|use\s+before)\b|pao|period\s+after\s+opening|(?:fda|ce|ukca|eac)\b|recycl(?:e|ing)|responsible\s+person|imported\s+by|address|(?:is\s+a\s+)?trademark\s+of)\b"#

    /// Extracts only the ingredient list section(s) from OCR text so brand names, directions,
    /// warnings, and marketing copy do not reach downstream ingredient matching.
    public static func extractIngredientSection(from rawText: String) -> String? {
        let rawLines = rawText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !rawLines.isEmpty else { return nil }

        var collectedLines: [String] = []
        var nonExcludedLines: [String] = []
        var foundExplicitHeading = false
        var inIngredientSection = false

        for line in rawLines {
            if let headingMatch = matchIngredientHeading(in: line) {
                foundExplicitHeading = true
                inIngredientSection = true

                // Preserve "Active Ingredients:" / "Inactive Ingredients:" prefix if present,
                // or keep the remainder after "Ingredients:", trimming any same-line trailing section.
                let body = truncateTrailingNonIngredientSection(in: headingMatch.keptLine)
                if !body.isEmpty {
                    collectedLines.append(body)
                }
                if headingMatch.truncatedByTrailingSection {
                    inIngredientSection = false
                }
                continue
            }

            if isNonIngredientHeading(line) {
                inIngredientSection = false
                continue
            }

            if inIngredientSection {
                if isStandaloneFooterLine(line) {
                    inIngredientSection = false
                    continue
                }
                let (trimmedLine, hitTrailing) = splitAtInlineTrailingSection(line)
                if !trimmedLine.isEmpty {
                    collectedLines.append(trimmedLine)
                }
                if hitTrailing {
                    inIngredientSection = false
                }
            } else {
                nonExcludedLines.append(line)
            }
        }

        if foundExplicitHeading {
            let joined = collectedLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return joined.isEmpty ? nil : joined
        }

        // No explicit heading (e.g. a cropped photo of just the INCI list):
        // accept only if delimited like a real ingredient list and free of front-of-bottle marketing prose.
        let unheadedCandidate = nonExcludedLines.joined(separator: "\n")
        return looksLikeUnheadedIngredientList(unheadedCandidate) ? unheadedCandidate : nil
    }

    private struct HeadingMatch {
        let keptLine: String
        let truncatedByTrailingSection: Bool
    }

    private static func matchIngredientHeading(in line: String) -> HeadingMatch? {
        for pattern in ingredientHeadingPatterns {
            guard let range = line.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else {
                continue
            }
            let heading = String(line[range])
            let remainder = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)

            // Normalize Active/Inactive/Other/May Contain subheadings to colon form so
            // IngredientLabelParser strips them regardless of dash or parenthetical delimiters.
            let (cleanRemainder, hitTrailing) = splitAtInlineTrailingSection(remainder)
            let kept: String
            if let subHeading = normalizedSubHeading(from: heading) {
                // Keep the heading even when nothing follows it on the line ("Inactive Ingredients:" on its
                // own line), so later steps can still tell where one section ends and the next begins.
                kept = cleanRemainder.isEmpty ? subHeading : "\(subHeading) \(cleanRemainder)"
            } else {
                kept = cleanRemainder
            }
            return HeadingMatch(keptLine: kept, truncatedByTrailingSection: hitTrailing)
        }
        return nil
    }

    private static func normalizedSubHeading(from heading: String) -> String? {
        let lower = heading.lowercased()
        if lower.contains("inactive") {
            return "Inactive Ingredients:"
        }
        if lower.contains("active") {
            return "Active Ingredients:"
        }
        if lower.contains("other") {
            return "Other Ingredients:"
        }
        if lower.contains("may") && lower.contains("contain") {
            return "May Contain:"
        }
        return nil
    }

    private static func isNonIngredientHeading(_ line: String) -> Bool {
        line.range(of: nonIngredientHeadingPattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func truncateTrailingNonIngredientSection(in text: String) -> String {
        splitAtInlineTrailingSection(text).0
    }

    private static func splitAtInlineTrailingSection(_ line: String) -> (String, Bool) {
        let ranges = [inlineTrailingNonIngredientPattern, packagingFooterPattern].compactMap {
            line.range(of: $0, options: [.regularExpression, .caseInsensitive])
        }
        guard let range = ranges.min(by: { $0.lowerBound < $1.lowerBound }) else {
            return (line.trimmingCharacters(in: .whitespacesAndNewlines), false)
        }
        var boundary = range.lowerBound
        // Vision can merge the last all-caps ingredient with a mixed-case company footer:
        // "LINALOOL Jergens Skincare Experts lions or comments? Corp". Once a footer
        // is confirmed, exclude the company name before its marker as well. Casing alone
        // never ends a list, so mixed-case ingredient names remain reviewable.
        if let transition = line.range(of: #"^[^\p{Ll}\n]*\p{Lu}[^\p{Ll}\n]*?\s+(?=\p{Lu}\p{Ll})"#,
                                       options: .regularExpression),
           transition.upperBound < boundary {
            boundary = transition.upperBound
        } else if line.range(of: #"\bskin\s*care\s+experts?\b"#,
                             options: [.regularExpression, .caseInsensitive]) != nil {
            // With no casing or separator between the ingredient and company name,
            // their boundary is ambiguous. Omit that final entry for manual review
            // rather than submitting the company name as part of an ingredient.
            boundary = line[..<boundary].lastIndex(where: { ",;•".contains($0) || $0.isNewline })
                ?? line.startIndex
        }
        let prefix = String(line[..<boundary]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (prefix, true)
    }

    // Recognize surviving footer fragments even when OCR loses "Questions" or
    // "is a trademark of". These are packaging prose, never INCI ingredient names.
    private static let packagingFooterPattern =
        #"(?:\(?\s*\b(?:code\s+)?f\s*\.\s*i\s*\.\s*l\s*\.|\b(?:keep\s+upright|while\s+pumping|skin\s*care\s+experts?|(?:or\s+)?comments?\s*\?|(?:registered\s+)?trademark|copyright|all\s+rights\s+reserved|customer\s+(?:care|service)|corp(?:oration)?\b)|(?<!\d)\d[\d\s-]{10,}\d(?!\d))"#

    private static func isStandaloneFooterLine(_ line: String) -> Bool {
        let lower = line.lowercased()
        if lower.hasPrefix("www.") || lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return true
        }
        if line.range(of: #"^[\d\s-]{8,}$"#, options: .regularExpression) != nil {
            return true
        }
        if line.range(of: #"^\d+(?:\.\d+)?\s*(?:ml|fl\.?\s*oz|oz|g)\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return true
        }
        return false
    }

    /// Drops OCR artifacts and packaging/regulatory text that can survive a partial heading match.
    /// Unknown alphabetic ingredient names remain reviewable; this check only rejects clear non-ingredient data.
    static func isIngredientCandidate(_ value: String) -> Bool {
        let candidate = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard candidate.unicodeScalars.contains(where: CharacterSet.letters.contains),
              candidate.range(of: #"^[\d\s./-]+$"#, options: .regularExpression) == nil,
              !isNonIngredientHeading(candidate),
              candidate.range(of: inlineTrailingNonIngredientPattern, options: [.regularExpression, .caseInsensitive]) == nil,
              candidate.range(of: packagingFooterPattern, options: [.regularExpression, .caseInsensitive]) == nil,
              candidate.range(of: #"^(?:made\s+in|product\s+of|country\s+of\s+(?:origin|manufacture)|origin\s*:|regulatory(?:\s+(?:information|data))?|barcode|bar\s*code|ean|upc|gtin|sku|lot|batch|mfg|exp|expiry|expiration|best\s+before|use\s+before|pao|period\s+after\s+opening|fda|ce|ukca|eac|recycl(?:e|ing)|distributed\s+by|manufactured\s+(?:by|for|in)|imported\s+by|responsible\s+person|address)\b"#,
              options: [.regularExpression, .caseInsensitive]) == nil else {
            return false
        }
        return true
    }

    private static func looksLikeUnheadedIngredientList(_ text: String) -> Bool {
        let delimiterCount = text.filter { $0 == "," || $0 == ";" || $0 == "•" }.count
        guard delimiterCount >= 3 else { return false }

        // Marketing blurbs ("Hydrating cleanser with ceramides, niacinamide, and glycerin")
        // use prose conjunctions that INCI lists avoid.
        if text.range(of: #",\s+and\s+"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return false
        }

        let candidates = IngredientLabelParser.ingredientNames(in: text)
        guard candidates.count >= 4 else { return false }

        // A short average hides long marketing paragraphs among many short INCI names.
        // A headingless crop must contain only plausible entries; otherwise ask for
        // a closer scan instead of presenting bottle copy as ingredients.
        guard candidates.allSatisfy({ candidate in
            isIngredientCandidate(candidate)
                && candidate.count <= 120
                && candidate.split(whereSeparator: \.isWhitespace).count <= 10
                && candidate.range(of: #"[!?™®]|\b(?:cleanses|hydrates|controls|disrupting|technology|dermatologist|non-comedogenic|skin\s+barrier)\b"#,
                                   options: [.regularExpression, .caseInsensitive]) == nil
        }) else { return false }

        let totalWords = candidates.reduce(0) { count, name in
            count + name.split(whereSeparator: \.isWhitespace).count
        }
        let averageWords = Double(totalWords) / Double(candidates.count)
        return averageWords <= 5.0
    }

    /// Groups observations that share a horizontal band (in Vision's bottom-left coordinates)
    /// and sorts top-to-bottom, then left-to-right within each visual line.
    public static func orderObservationsIntoLines(_ observations: [RecognizedObservation]) -> [String] {
        guard !observations.isEmpty else { return [] }

        // Rotated barcode digits are not horizontal label text. Preserve them for
        // raw-text review after the label instead of inserting them mid-ingredient.
        let verticalNumbers = observations.filter {
            $0.boundingBox.height > $0.boundingBox.width * 1.5
                && !$0.text.unicodeScalars.contains(where: CharacterSet.letters.contains)
        }
        let horizontalObservations = observations.filter { !verticalNumbers.contains($0) }

        // Sort top-to-bottom first (larger midY is higher in the image).
        let topToBottom = horizontalObservations.sorted { lhs, rhs in
            if abs(lhs.boundingBox.midY - rhs.boundingBox.midY) > 0.0001 {
                return lhs.boundingBox.midY > rhs.boundingBox.midY
            }
            return lhs.boundingBox.minX < rhs.boundingBox.minX
        }

        var rows: [[RecognizedObservation]] = []
        for item in topToBottom {
            if var lastRow = rows.last, let anchor = lastRow.first {
                let tolerance = max(min(anchor.boundingBox.height, item.boundingBox.height) * 0.55, 0.002)
                // Neighboring rows often have overlapping Vision boxes. Only join
                // fragments that also sit beside each other, never stacked text.
                let sitsBesideRow = lastRow.allSatisfy {
                    min($0.boundingBox.maxX, item.boundingBox.maxX)
                        - max($0.boundingBox.minX, item.boundingBox.minX) <= 0.002
                }
                if sitsBesideRow && abs(anchor.boundingBox.midY - item.boundingBox.midY) <= tolerance {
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
        } + verticalNumbers.map(\.text)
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
