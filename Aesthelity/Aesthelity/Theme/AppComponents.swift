//
//  AppComponents.swift
//  Aesthelity
//
//  Standard reusable SwiftUI components adhering to the Aesthelity design specifications.
//

import SwiftUI

// MARK: - AppCard

/// A surface card component conforming to the design specifications:
/// - Background: Surface/Card Background (#F5F5F5)
/// - Corner Radius: 12pt
/// - Shadow: Y: 4, Blur: 10, 10% opacity
/// - Padding: Standard 16pt
public struct AppCard<Content: View>: View {
    private let content: Content
    private let padding: CGFloat
    
    public init(padding: CGFloat = AppTheme.Spacing.screenPadding, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }
    
    public var body: some View {
        content
            .appCardStyle(padding: padding)
    }
}

// MARK: - AppBadge (Tag / Pill)

/// A compact badge component for tags, skin concerns, ingredient safety, and routine steps.
public struct AppBadge: View {
    public enum Style {
        case accent
        case neutral
        case subtle
        
        var backgroundColor: Color {
            switch self {
            case .accent: return AppTheme.Colors.accentLight
            case .neutral: return AppTheme.Colors.cardBackground
            case .subtle: return AppTheme.Colors.primaryText.opacity(0.06)
            }
        }
        
        var foregroundColor: Color {
            switch self {
            case .accent: return AppTheme.Colors.accent
            case .neutral: return AppTheme.Colors.primaryText
            case .subtle: return AppTheme.Colors.secondaryText
            }
        }
    }
    
    let text: String
    let icon: String?
    let style: Style
    
    public init(_ text: String, icon: String? = nil, style: Style = .accent) {
        self.text = text
        self.icon = icon
        self.style = style
    }
    
    public var body: some View {
        HStack(spacing: 4) {
            if let icon = icon {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(AppTheme.Typography.captionBold)
        }
        .foregroundStyle(style.foregroundColor)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(style.backgroundColor)
        .clipShape(Capsule())
        .accessibilityElement(children: .combine)
    }
}

// MARK: - AppSectionHeader

/// A reusable section header displaying a title (24pt Bold) with optional action button.
public struct AppSectionHeader: View {
    let title: String
    let subtitle: String?
    let actionTitle: String?
    let onAction: (() -> Void)?
    
    public init(
        title: String,
        subtitle: String? = nil,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.actionTitle = actionTitle
        self.onAction = onAction
    }
    
    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(AppTheme.Typography.title)
                    .foregroundStyle(AppTheme.Colors.primaryText)
                
                Spacer()
                
                if let actionTitle = actionTitle, let onAction = onAction {
                    Button(action: onAction) {
                        Text(actionTitle)
                            .font(AppTheme.Typography.subheadline)
                            .foregroundStyle(AppTheme.Colors.accent)
                    }
                }
            }
            
            if let subtitle = subtitle {
                Text(subtitle)
                    .font(AppTheme.Typography.subheadline)
                    .foregroundStyle(AppTheme.Colors.secondaryText)
            }
        }
    }
}

// MARK: - RoutineStepCard (Sprint 1 Sample Component)

/// Routine step card matching Sprint 1 RT-01 requirements.
public struct RoutineStepCard: View {
    let stepNumber: Int
    let title: String
    let productType: String
    let isCompleted: Bool
    let onToggle: () -> Void
    
    public init(
        stepNumber: Int,
        title: String,
        productType: String,
        isCompleted: Bool,
        onToggle: @escaping () -> Void
    ) {
        self.stepNumber = stepNumber
        self.title = title
        self.productType = productType
        self.isCompleted = isCompleted
        self.onToggle = onToggle
    }
    
    public var body: some View {
        AppCard {
            HStack(spacing: AppTheme.Spacing.md) {
                // Step Indicator
                ZStack {
                    Circle()
                        .fill(isCompleted ? AppTheme.Colors.accent : AppTheme.Colors.primaryBackground)
                        .frame(width: 36, height: 36)
                        .overlay(
                            Circle()
                                .stroke(AppTheme.Colors.accent, lineWidth: 1.5)
                        )
                    
                    if isCompleted {
                        Image(systemName: "checkmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                    } else {
                        Text("\(stepNumber)")
                            .font(AppTheme.Typography.subheadline)
                            .foregroundStyle(AppTheme.Colors.primaryText)
                    }
                }
                .accessibilityHidden(true)

                // Content
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(AppTheme.Typography.headline)
                        .foregroundStyle(AppTheme.Colors.primaryText)

                    Text(productType)
                        .font(AppTheme.Typography.subheadline)
                        .foregroundStyle(AppTheme.Colors.secondaryText)
                }

                Spacer()

                // Toggle Button
                Button(action: onToggle) {
                    Image(systemName: isCompleted ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 24))
                        .foregroundStyle(isCompleted ? AppTheme.Colors.accent : AppTheme.Colors.secondaryText)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("\(title) step")
                .accessibilityValue(isCompleted ? "Completed" : "Not completed")
            }
        }
    }
}

// MARK: - AnalysisFindingCard (Sprint 1 Sample Component)

/// Explanatory analysis card matching Sprint 1 AN-01 requirements.
public struct AnalysisFindingCard: View {
    public struct Detail: Hashable {
        let label: String
        let value: String

        public init(_ label: String, _ value: String) {
            self.label = label
            self.value = value
        }
    }

    let headline: String
    let explanation: String
    let tag: String
    let tagIcon: String
    let tagStyle: AppBadge.Style
    let details: [Detail]
    let reason: String?
    let note: String?
    
    public init(
        headline: String,
        explanation: String,
        tag: String = "Compatibility Notice",
        tagIcon: String = "sparkles",
        tagStyle: AppBadge.Style = .accent,
        details: [Detail] = [],
        reason: String? = nil,
        note: String? = nil
    ) {
        self.headline = headline
        self.explanation = explanation
        self.tag = tag
        self.tagIcon = tagIcon
        self.tagStyle = tagStyle
        self.details = details
        self.reason = reason
        self.note = note
    }
    
    public var body: some View {
        AppCard {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                HStack {
                    AppBadge(tag, icon: tagIcon, style: tagStyle)
                    Spacer()
                }
                
                Text(headline)
                    .font(AppTheme.Typography.headline)
                    .foregroundStyle(AppTheme.Colors.primaryText)
                
                ForEach(details, id: \.self) { detail in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(detail.label)
                            .font(AppTheme.Typography.captionBold)
                            .foregroundStyle(AppTheme.Colors.secondaryText)
                        Text(detail.value)
                            .font(AppTheme.Typography.subheadline)
                            .foregroundStyle(AppTheme.Colors.primaryText)
                    }
                    .accessibilityElement(children: .combine)
                }

                Text(explanation)
                    .font(AppTheme.Typography.body)
                    .foregroundStyle(AppTheme.Colors.secondaryText)
                    .lineSpacing(3)

                if let reason {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Why this finding was generated")
                            .font(AppTheme.Typography.captionBold)
                            .foregroundStyle(AppTheme.Colors.secondaryText)
                        Text(reason)
                            .font(AppTheme.Typography.subheadline)
                            .foregroundStyle(AppTheme.Colors.primaryText)
                    }
                    .accessibilityElement(children: .combine)
                }

                if let note {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.top, 2)
                            .accessibilityHidden(true)
                        Text(note)
                            .font(AppTheme.Typography.caption)
                    }
                    .foregroundStyle(AppTheme.Colors.primaryText)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

// MARK: - ConfidenceCard (Routine Compatibility Card)

/// A card component conforming to the Aesthelity design specifications displaying
/// the user's routine confidence score and AM/PM routine breakdown.
public struct ConfidenceCard: View {
    public let score: Int
    public let title: String
    public let subtitle: String
    public let amSteps: Int
    public let pmSteps: Int
    public let amBadgeText: String?
    public let pmBadgeText: String?
    public let onTap: (() -> Void)?
    
    public init(
        score: Int = 82,
        title: String = "CONFIDENCE SCORE",
        subtitle: String = "Routine compatibility",
        amSteps: Int = 4,
        pmSteps: Int = 5,
        amBadgeText: String? = nil,
        pmBadgeText: String? = nil,
        onTap: (() -> Void)? = nil
    ) {
        self.score = score
        self.title = title
        self.subtitle = subtitle
        self.amSteps = amSteps
        self.pmSteps = pmSteps
        self.amBadgeText = amBadgeText
        self.pmBadgeText = pmBadgeText
        self.onTap = onTap
    }
    
    public var body: some View {
        Button(action: {
            onTap?()
        }) {
            cardBody
        }
        .buttonStyle(.plain)
        .disabled(onTap == nil)
    }
    
    private var cardBody: some View {
        HStack(alignment: .center) {
            // Left Column: Title, Percentage Score, and Subtitle
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .scaledFont(size: 12, weight: .medium)
                    .tracking(0.5)
                    .foregroundStyle(AppTheme.Semantic.inkPrimary)
                
                Text("\(score)%")
                    .scaledFont(size: 28, weight: .bold)
                    .foregroundStyle(AppTheme.Semantic.inkPrimary)
                
                Text(subtitle)
                    .scaledFont(size: 13, weight: .regular)
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
            }
            .frame(maxWidth: 160, alignment: .leading)
            
            Spacer()
            
            // Right Column: AM / PM Step Count Badges
            VStack(spacing: 8) {
                Text(amBadgeText ?? "AM: \(amSteps) steps")
                    .scaledFont(size: 12, weight: .medium)
                    .foregroundStyle(AppTheme.Semantic.inkInverse)
                    .frame(width: 110, height: 26)
                    .background(AppTheme.Semantic.inkAccent)
                    .clipShape(Capsule())
                
                Text(pmBadgeText ?? "PM: \(pmSteps) steps")
                    .scaledFont(size: 12, weight: .medium)
                    .foregroundStyle(AppTheme.Semantic.inkInverse)
                    .frame(width: 110, height: 26)
                    .background(AppTheme.Semantic.inkBrand)
                    .clipShape(Capsule())
            }
            .frame(width: 110)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 21)
        .frame(maxWidth: .infinity)
        .background(
            ZStack {
                LinearGradient(
                    colors: [
                        AppTheme.Semantic.confidenceGradientStart,
                        AppTheme.Semantic.confidenceGradientEnd
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Circle()
                    .fill(AppTheme.Semantic.surfaceAccent.opacity(0.12))
                    .frame(width: 140, height: 140)
                    .offset(x: 100, y: -20)
                Circle()
                    .fill(AppTheme.Semantic.gradientStart.opacity(0.2))
                    .frame(width: 120, height: 120)
                    .offset(x: -80, y: 30)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.cardLarge, style: .continuous))
    }
}

// MARK: - AppButton & Button Variations

/// A standardized button component matching the Aesthelity design system.
/// Supports BrandPill (Capsule) and Labeled (RoundedRectangle 14pt) variations,
/// with Default, Pressed, Disabled, and Loading states.
public struct AppButton: View {
    public var title: String
    public var systemImage: String?
    public var variant: AppButtonVariant
    public var isLoading: Bool
    public var minHeight: CGFloat
    public var action: () -> Void
    
    public init(
        _ title: String,
        systemImage: String? = nil,
        variant: AppButtonVariant = .primary,
        isLoading: Bool = false,
        minHeight: CGFloat = 44,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.variant = variant
        self.isLoading = isLoading
        self.minHeight = minHeight
        self.action = action
    }
    
    public var body: some View {
        Button(action: action) {
            if let systemImage = systemImage {
                Label(title, systemImage: systemImage)
            } else {
                Text(title)
            }
        }
        .buttonStyle(AppButtonStyle(variant: variant, isLoading: isLoading, minHeight: minHeight))
    }
}

/// Convenience view for BrandPill button variation (Capsule, Rich Brand Brown #6F4E37).
public struct BrandPillButton: View {
    public var title: String
    public var systemImage: String?
    public var isLoading: Bool
    public var minHeight: CGFloat
    public var action: () -> Void
    
    public init(
        _ title: String,
        systemImage: String? = nil,
        isLoading: Bool = false,
        minHeight: CGFloat = 44,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.isLoading = isLoading
        self.minHeight = minHeight
        self.action = action
    }
    
    public var body: some View {
        AppButton(
            title,
            systemImage: systemImage,
            variant: .brandPill,
            isLoading: isLoading,
            minHeight: minHeight,
            action: action
        )
    }
}

/// Convenience view for Labeled button variations (Primary, Secondary, Tertiary, Destructive).
public struct LabeledButton: View {
    public var title: String
    public var systemImage: String?
    public var variant: AppButtonVariant
    public var isLoading: Bool
    public var minHeight: CGFloat
    public var action: () -> Void
    
    public init(
        _ title: String,
        systemImage: String? = nil,
        variant: AppButtonVariant = .primary,
        isLoading: Bool = false,
        minHeight: CGFloat = 44,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.variant = variant
        self.isLoading = isLoading
        self.minHeight = minHeight
        self.action = action
    }
    
    public var body: some View {
        AppButton(
            title,
            systemImage: systemImage,
            variant: variant,
            isLoading: isLoading,
            minHeight: minHeight,
            action: action
        )
    }
}

// MARK: - Previews

#Preview("Confidence Card") {
    VStack(alignment: .leading, spacing: 0) {
        ConfidenceCard(
            score: 82,
            title: "CONFIDENCE SCORE",
            subtitle: "Routine compatibility",
            amSteps: 4,
            pmSteps: 5
        )
        .padding(.horizontal, 24)
        .padding(.top, 40)
        
        Spacer()
    }
    .padding(0)
    .frame(width: 390, height: 844, alignment: .topLeading)
    .background(AppTheme.Semantic.surfaceBase)
}

#Preview("Button Variations - Design Spec") {
    ScrollView {
        VStack(spacing: 24) {
            // BrandPill Section
            VStack(alignment: .leading, spacing: 10) {
                Text("BUTTON / BRANDPILL")
                    .scaledFont(size: 13, weight: .bold)
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
                
                BrandPillButton("BrandPill · Default") {}
                BrandPillButton("BrandPill · Disabled") {}
                    .disabled(true)
                BrandPillButton("BrandPill · Loading", isLoading: true) {}
            }
            
            // Labeled - Primary
            VStack(alignment: .leading, spacing: 10) {
                Text("BUTTON / LABELED · PRIMARY")
                    .scaledFont(size: 13, weight: .bold)
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
                
                LabeledButton("Primary · Default", variant: .primary) {}
                LabeledButton("Primary · Disabled", variant: .primary) {}
                    .disabled(true)
                LabeledButton("Primary · Loading", variant: .primary, isLoading: true) {}
            }
            
            // Labeled - Secondary
            VStack(alignment: .leading, spacing: 10) {
                Text("BUTTON / LABELED · SECONDARY")
                    .scaledFont(size: 13, weight: .bold)
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
                
                LabeledButton("Secondary · Default", variant: .secondary) {}
                LabeledButton("Secondary · Disabled", variant: .secondary) {}
                    .disabled(true)
                LabeledButton("Secondary · Loading", variant: .secondary, isLoading: true) {}
            }
            
            // Labeled - Tertiary
            VStack(alignment: .leading, spacing: 10) {
                Text("BUTTON / LABELED · TERTIARY")
                    .scaledFont(size: 13, weight: .bold)
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
                
                LabeledButton("Tertiary · Default", variant: .tertiary) {}
                LabeledButton("Tertiary · Disabled", variant: .tertiary) {}
                    .disabled(true)
                LabeledButton("Tertiary · Loading", variant: .tertiary, isLoading: true) {}
            }
            
            // Labeled - Destructive
            VStack(alignment: .leading, spacing: 10) {
                Text("BUTTON / LABELED · DESTRUCTIVE")
                    .scaledFont(size: 13, weight: .bold)
                    .foregroundStyle(AppTheme.Semantic.inkSecondary)
                
                LabeledButton("Destructive · Default", variant: .destructive) {}
                LabeledButton("Destructive · Disabled", variant: .destructive) {}
                    .disabled(true)
                LabeledButton("Destructive · Loading", variant: .destructive, isLoading: true) {}
            }
        }
        .padding(20)
    }
    .background(AppTheme.Semantic.surfaceBase)
}

// MARK: - Analysis results


struct AnalysisCoverageCard: View {
    let response: AnalysisResponsePayload
    /// Product names by ID, so the card can say which product needs attention.
    var productNames: [String: String] = [:]
    @State private var showDetails = false

    private var limited: [KnowledgeLimitation] { response.knowledgeLimitations }
    private var unidentified: [AnalysisUnidentifiedRowPayload] { response.coverage?.unidentifiedRows ?? [] }
    private var hints: [String] { response.missingInformationHints(productNames: productNames) }
    private var isComplete: Bool { !response.hasIncompleteAssessment }

    private func names(_ ids: [String]) -> String {
        ids.map { productNames[$0] ?? "one of your products" }.joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Always visible: identity, limited information, and anything the person can act on.
            Label(response.noRulesApply ? "No saved rules apply" : (response.coverage?.identitySummary ?? "Analysis coverage"),
                  systemImage: isComplete ? "checkmark.shield" : "info.circle")
                .font(.headline)
            if let summary = response.knowledgeSummary {
                Text(summary).font(.subheadline)
            }
            if isComplete && !response.noRulesApply {
                Text("We check identities, recorded allergies and a set of reviewed interactions. This does not mean everything was checked.")
                    .font(.caption)
            }
            if !unidentified.isEmpty {
                let shown = unidentified.prefix(3).map { "\u{201C}\($0.originalText)\u{201D}" }.joined(separator: ", ")
                Text("Not identified: \(shown)\(unidentified.count > 3 ? " and \(unidentified.count - 3) more" : "")")
                    .font(.subheadline)
                    .accessibilityIdentifier("coverage-unidentified")
            }
            if !hints.isEmpty {
                ForEach(hints, id: \.self) { hint in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "arrow.right.circle").accessibilityHidden(true)
                        Text(hint).font(.subheadline)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("missing-info-hint")
                }
            }
            if let allergyCheck = response.coverage?.allergyCheck {
                ForEach(allergyCheck.notFoundLines, id: \.self) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
                        Text(line).font(.caption)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("allergy-check-line")
                }
                if let note = allergyCheck.noteLine { Text(note).font(.caption) }
            }

            DisclosureGroup(isExpanded: $showDetails) {
                details.padding(.top, 8)
            } label: {
                Text(limited.isEmpty ? "What was checked" : "Which ingredients and checks")
                    .font(.subheadline.weight(.semibold))
            }
            .accessibilityIdentifier("coverage-details")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(AppTheme.Semantic.inkPrimary)
        .background((isComplete ? Color.gray : Color.orange).opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityIdentifier("coverage-card")
    }

    @ViewBuilder
    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(limited) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.subheadline.weight(.semibold))
                    Text("Identified · in \(names(item.productIDs))").font(.caption)
                    Text("\(item.checksText): limited information. \(item.reasonText)").font(.caption)
                    Text(item.nextStep).font(.caption).foregroundStyle(AppTheme.Semantic.inkSecondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("limited-ingredient")
            }
            ForEach(Array(unidentified.enumerated()), id: \.offset) { _, row in
                Text("Not identified: \(row.originalText) · \(productNames[row.productID] ?? "one of your products")")
                    .font(.caption)
            }
            ForEach(Array(response.otherCoverageGaps.filter { $0.ruleID != "coverage.unresolved-input" }.enumerated()),
                    id: \.offset) { _, finding in
                Text("\(finding.coverageTitle): \(finding.plainLanguageReason ?? finding.explanation)")
                    .font(.caption)
            }
            if let checks = response.coverage?.checks {
                ForEach(["identity", "recordedAllergens", "interactions", "skinProfile"].filter { checks[$0] != nil }
                        + checks.keys.sorted().filter { !["identity", "recordedAllergens", "interactions", "skinProfile"].contains($0) },
                        id: \.self) { key in
                    if let check = checks[key] {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(AnalysisCheckCoveragePayload.title(key)): \(check.statusLabel)")
                                .font(.caption.weight(.semibold))
                            Text(check.scope).font(.caption2).foregroundStyle(AppTheme.Semantic.inkSecondary)
                        }
                    }
                }
            }
            Text("A check without enough information is not a safety conclusion. Supported findings are shown separately.")
                .font(.caption)
        }
    }
}

extension AnalysisFindingOutcome {
    /// Conflict and allergen are red, caution is orange, anything we could not read is gray.
    var tint: Color {
        switch self {
        case .conflict, .allergen: return .red
        case .caution: return .orange
        case .unknown: return .gray
        }
    }
}

extension AnalysisFindingPayload {
    var outcomeTint: Color {
        guard case .known(let value) = outcome else { return .gray }
        return value.tint
    }
}

struct AnalysisFindingBadge: View {
    let finding: AnalysisFindingPayload

    private var tint: Color { finding.outcomeTint }

    var body: some View {
        if let label = finding.badgeLabel {
            Text(label)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .foregroundStyle(AppTheme.Semantic.inkPrimary)
                .background(tint.opacity(0.18), in: Capsule())
        }
    }
}

struct AnalysisFindingDetails: View {
    let finding: AnalysisFindingPayload

    var body: some View {
        if let reason = finding.plainLanguageReason, !reason.isEmpty {
            Text(reason).font(.caption).foregroundStyle(AppTheme.Semantic.inkSecondary)
        }
        if let ingredients = finding.affectedIngredientText {
            Text(ingredients).font(.caption)
        }
        ForEach(Array((finding.evidence ?? []).enumerated()), id: \.offset) { _, reference in
            VStack(alignment: .leading, spacing: 3) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Source")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(AppTheme.Semantic.inkBrand)
                    Text(reference.source.title).font(.caption.weight(.semibold))
                    Text(reference.source.publisher).font(.caption)
                    Text(reference.claim).font(.caption)
                }
                .accessibilityElement(children: .combine)
                if let url = URL(string: reference.source.url), url.scheme == "https" {
                    Link("View source", destination: url)
                        .font(.caption.weight(.semibold))
                }
            }
        }
        ForEach(Array(finding.limitations.enumerated()), id: \.offset) { _, limitation in
            Text(limitation).font(.caption)
        }
    }
}


/// A progress bar for one request whose real progress is unknown. It fills along a slowing curve and
/// holds near the end until the request finishes, then the screen removes it. It is an estimate, not a measurement.
struct AnalysisProgressBar: View {
    /// Roughly how long a first analysis takes. The bar reaches about two thirds of the way by then.
    var expectedSeconds: Double = 45
    @State private var startedAt = Date()

    static func fraction(elapsed: Double, expectedSeconds: Double) -> Double {
        guard elapsed > 0, expectedSeconds > 0 else { return 0 }
        return 0.95 * (1 - exp(-elapsed / (expectedSeconds * 0.9)))
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.1)) { context in
            let elapsed = context.date.timeIntervalSince(startedAt)
            ProgressView(value: Self.fraction(elapsed: elapsed, expectedSeconds: expectedSeconds))
                .progressViewStyle(.linear)
                .tint(AppTheme.Semantic.inkBrand)
        }
        .onAppear { startedAt = Date() }
        .accessibilityLabel("Analysis in progress")
        .accessibilityIdentifier("analysis-progress")
    }
}

/// Shared Library-style title for the four primary tabs.
struct PrimaryTabTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .scaledFont(size: 32, weight: .bold)
            .foregroundStyle(Color(hex: "#43281C"))
            .frame(minHeight: 44, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}
