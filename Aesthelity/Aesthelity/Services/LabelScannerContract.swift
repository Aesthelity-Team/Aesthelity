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
    /// Portion of `rawText` identified as the ingredient list, or `nil` when none was detected.
    public let ingredientSectionText: String?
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
        self.ingredientSectionText = VisionLabelTextExtractor.extractIngredientSection(from: rawText)
        self.averageConfidence = averageConfidence
        self.source = source
        self.capturedAt = capturedAt
    }

    public init(
        rawText: String,
        recognizedLines: [String],
        ingredientSectionText: String?,
        averageConfidence: Float,
        source: ScanCaptureSource,
        capturedAt: Date = Date()
    ) {
        self.rawText = rawText
        self.recognizedLines = recognizedLines
        self.ingredientSectionText = ingredientSectionText
        self.averageConfidence = averageConfidence
        self.source = source
        self.capturedAt = capturedAt
    }

    /// True when an ingredient list section was identified and yielded at least one candidate name.
    public var hasIdentifiedIngredients: Bool {
        !parsedIngredientCandidates.isEmpty
    }

    /// Candidate ingredient names parsed solely from `ingredientSectionText` via `IngredientLabelParser`,
    /// excluding brand names, directions, warnings, and other non-ingredient packaging text.
    public var parsedIngredientCandidates: [String] {
        guard let ingredientSectionText, !ingredientSectionText.isEmpty else {
            return []
        }
        return IngredientLabelParser.ingredientNames(in: Self.joiningWrappedLines(in: ingredientSectionText))
            .filter(VisionLabelTextExtractor.isIngredientCandidate)
    }

    /// Printed labels wrap long ingredient names across lines ("Sodium" / "Hyaluronate"), and OCR returns
    /// one line per row. `IngredientLabelParser` treats every line break as a separator, so wrapped names
    /// would split in two. The label is cut into sections at headings such as "Active Ingredients:" or
    /// "Inactive Ingredients:", and each section is judged on its own. In a section that uses commas,
    /// semicolons, or bullets, a line break that does not follow one of those is a wrap and is joined with
    /// a space. A section with no such separators is one ingredient per line and is left alone, even when
    /// another section of the same label uses commas.
    static func joiningWrappedLines(in text: String) -> String {
        // Vision sometimes reads a printed comma as a period in all-caps INCI
        // lists ("GLYCERIN." or "CERAMIDE NP."). Restore those separators before
        // joining wrapped rows, while leaving decimals and botanical abbreviations.
        let normalizedSeparators = text.replacingOccurrences(
            of: #"\b([A-Z][A-Z0-9/-]{2,}|CERAMIDE\s+[A-Z]{2,3})\.(?=\s|$)"#,
            with: "$1,", options: .regularExpression
        )
        let lines = normalizedSeparators
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard lines.count > 1 else { return normalizedSeparators }

        let subheading = #"^(?:(?:active|inactive|other)\s+ingredients?\s*:|may\s+contain)"#
        var sections: [[String]] = []
        for line in lines {
            let startsSection = line.range(of: subheading, options: [.regularExpression, .caseInsensitive]) != nil
            if startsSection || sections.isEmpty {
                sections.append([line])
            } else {
                sections[sections.count - 1].append(line)
            }
        }

        return sections
            .flatMap { joiningWrappedLines(inSection: $0) }
            .joined(separator: "\n")
    }

    private static func joiningWrappedLines(inSection lines: [String]) -> [String] {
        let separators: Set<Character> = [",", ";", "•"]

        // Only separators outside brackets count as list separators, so the comma in "Fragrance (Parfum, Linalool)"
        // does not turn a one-ingredient-per-line list into a comma list. Bracket depth carries across lines
        // because a parenthetical can wrap too. A comma between digits belongs to a name such as
        // "1,3-Butylene Glycol", not to the list.
        let usesListSeparators: Bool = {
            var depth = 0
            for line in lines {
                let characters = Array(line)
                for index in characters.indices {
                    let character = characters[index]
                    switch character {
                    case "(", "[", "{":
                        depth += 1
                    case ")", "]", "}":
                        depth = max(0, depth - 1)
                    default:
                        break
                    }
                    guard depth == 0, separators.contains(character) else { continue }
                    let insideNumber = character == ","
                        && index > 0 && characters[index - 1].isNumber
                        && index + 1 < characters.count && characters[index + 1].isNumber
                    if !insideNumber { return true }
                }
            }
            return false
        }()
        guard usesListSeparators else { return lines }

        var joined: [String] = []
        var current = ""
        for line in lines {
            if current.isEmpty {
                current = line
                continue
            }
            let previousEndsEntry = current.last.map { separators.contains($0) } ?? false
            let nextStartsEntry = line.first.map { $0 == "•" } ?? false
            if previousEndsEntry || nextStartsEntry {
                joined.append(current)
                current = line
            } else if current.hasSuffix("-") {
                // "Polyglyceryl-" / "3 Beeswax": keep the hyphen, drop the space the wrap would add.
                current += line
            } else {
                current += " " + line
            }
        }
        joined.append(current)
        return joined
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
    case noIngredientsDetected(rawText: String)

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
        case .noIngredientsDetected:
            return "Readable text was found, but no ingredient list was detected."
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
        case .noIngredientsDetected:
            return "Turn the bottle to frame the Ingredients section and try again, or upload a photo of the ingredient list."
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
    /// Latest scan output that contains an identified ingredient list for downstream matching.
    @Published public private(set) var latestOutput: LabelScanOutput?
    /// Latest raw OCR output for UI review, including attempts where no ingredient list was detected.
    @Published public private(set) var lastReviewOutput: LabelScanOutput?
    @Published public private(set) var isExtracting: Bool = false
    @Published public private(set) var lastError: LabelScanError?

    public var outputPublisher: AnyPublisher<LabelScanOutput?, Never> {
        $latestOutput.eraseToAnyPublisher()
    }

    /// Optional callback invoked only when a scan yields identifiable ingredient candidates.
    public var onOutput: ((LabelScanOutput) -> Void)?

    private let extractor: any LabelTextExtracting

    public init(
        extractor: any LabelTextExtracting = VisionLabelTextExtractor(),
        onOutput: ((LabelScanOutput) -> Void)? = nil
    ) {
        self.extractor = extractor
        self.onOutput = onOutput
    }

    /// Runs OCR extraction on captured or uploaded image data and updates `latestOutput` only when
    /// an identifiable ingredient list is found.
    @discardableResult
    public func extractLabelText(from imageData: Data, source: ScanCaptureSource) async -> Result<LabelScanOutput, LabelScanError> {
        isExtracting = true
        lastError = nil
        defer { isExtracting = false }

        do {
            let output = try await extractor.extractText(from: imageData, source: source)
            lastReviewOutput = output
            guard output.hasIdentifiedIngredients else {
                let error = LabelScanError.noIngredientsDetected(rawText: output.rawText)
                lastError = error
                return .failure(error)
            }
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
        lastReviewOutput = nil
        lastError = nil
    }
}
