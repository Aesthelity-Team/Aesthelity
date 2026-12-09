//
//  ScanView.swift
//  Aesthelity
//
//  Camera capture, photo upload, and on-device Vision OCR for ingredient labels (#42).
//

import AVFoundation
import PhotosUI
import SwiftUI
import UIKit

// MARK: - Scan Screen State

public enum ScanScreenState: String, CaseIterable, Identifiable {
    case viewfinder = "Viewfinder"
    case extracting = "Extracting Text"
    case extracted = "Extracted Text"
    case loading = "Analyzing"
    case saved = "Saved"
    case unableToReadLabel = "Unable to Read Label"
    case unableToReadBarcode = "Unable to Read Barcode"
    
    public var id: String { rawValue }
}

// MARK: - Scan Models & Data

public enum ScanMode: String, CaseIterable, Identifiable {
    case ingredients = "Ingredients"
    case barcode = "Barcode"
    
    public var id: String { rawValue }
    
    public var iconName: String {
        switch self {
        case .ingredients: return "text.viewfinder"
        case .barcode: return "barcode.viewfinder"
        }
    }

    public var usesBarcodeRecognition: Bool { self == .barcode }
}

public struct ScannedActiveIngredient: Identifiable, Equatable {
    public let id = UUID()
    public let name: String
    public let concentration: String
    public let role: String
    public let safetyLevel: IngredientSafetyLevel
    public let compatibilityNote: String
    
    public init(name: String, concentration: String, role: String, safetyLevel: IngredientSafetyLevel, compatibilityNote: String) {
        self.name = name
        self.concentration = concentration
        self.role = role
        self.safetyLevel = safetyLevel
        self.compatibilityNote = compatibilityNote
    }
}

public enum IngredientSafetyLevel: String, Equatable {
    case safe = "Harmonious"
    case caution = "Routine Caution"
    case clash = "Formula Clash"
    
    public var badgeColor: Color {
        switch self {
        case .safe: return Color(red: 0.62, green: 0.74, blue: 0.55) // #9EBD8D
        case .caution: return Color(red: 0.95, green: 0.78, blue: 0.45) // Amber
        case .clash: return Color(red: 0.95, green: 0.65, blue: 0.65) // Soft red
        }
    }
    
    public var textColor: Color {
        switch self {
        case .safe: return Color(red: 0.18, green: 0.32, blue: 0.14) // #2E5224
        case .caution: return Color(red: 0.45, green: 0.30, blue: 0.05)
        case .clash: return Color(red: 0.55, green: 0.15, blue: 0.18)
        }
    }
    
    public var iconName: String {
        switch self {
        case .safe: return "checkmark.circle.fill"
        case .caution: return "exclamationmark.triangle.fill"
        case .clash: return "xmark.octagon.fill"
        }
    }
}

public struct ScanHistoryItem: Identifiable, Equatable {
    public let id = UUID()
    public let brand: String
    public let productName: String
    public let timeAgo: String
    public let safetyText: String
    public let safetyLevel: IngredientSafetyLevel
    public let actives: [String]
    
    public init(brand: String, productName: String, timeAgo: String, safetyText: String, safetyLevel: IngredientSafetyLevel, actives: [String]) {
        self.brand = brand
        self.productName = productName
        self.timeAgo = timeAgo
        self.safetyText = safetyText
        self.safetyLevel = safetyLevel
        self.actives = actives
    }
}

// MARK: - Viewfinder Reticle Corner Shape

struct ReticleCornerShape: Shape {
    enum Corner {
        case topLeft, topRight, bottomLeft, bottomRight
    }
    
    let corner: Corner
    let length: CGFloat
    let cornerRadius: CGFloat
    
    func path(in rect: CGRect) -> Path {
        var path = Path()
        
        switch corner {
        case .topLeft:
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + length))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + cornerRadius))
            path.addQuadCurve(
                to: CGPoint(x: rect.minX + cornerRadius, y: rect.minY),
                control: CGPoint(x: rect.minX, y: rect.minY)
            )
            path.addLine(to: CGPoint(x: rect.minX + length, y: rect.minY))
            
        case .topRight:
            path.move(to: CGPoint(x: rect.maxX - length, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - cornerRadius, y: rect.minY))
            path.addQuadCurve(
                to: CGPoint(x: rect.maxX, y: rect.minY + cornerRadius),
                control: CGPoint(x: rect.maxX, y: rect.minY)
            )
            path.addLine(to: CGPoint(x: rect.maxX - length, y: rect.minY))
            
        case .bottomLeft:
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY - length))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - cornerRadius))
            path.addQuadCurve(
                to: CGPoint(x: rect.minX + cornerRadius, y: rect.maxY),
                control: CGPoint(x: rect.minX, y: rect.maxY)
            )
            path.addLine(to: CGPoint(x: rect.minX + length, y: rect.maxY))
            
        case .bottomRight:
            path.move(to: CGPoint(x: rect.maxX - length, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX - cornerRadius, y: rect.maxY))
            path.addQuadCurve(
                to: CGPoint(x: rect.maxX, y: rect.maxY - cornerRadius),
                control: CGPoint(x: rect.maxX, y: rect.maxY)
            )
            path.addLine(to: CGPoint(x: rect.maxX - length, y: rect.maxY))
        }
        
        return path
    }
}

// MARK: - Animated Viewfinder Hero View

public struct AestheticScannerViewfinder: View {
    @Binding var scanMode: ScanMode
    @Binding var isFlashlightOn: Bool
    var permissionStatus: CameraPermissionStatus
    var sessionState: CameraSessionState
    var isCameraHardwareAvailable: Bool
    var isSessionRunning: Bool
    var hasTorch: Bool
    var previewSession: AVCaptureSession?
    var onToggleTorch: ((Bool) -> Void)?
    var onTriggerScan: () -> Void
    
    // Animation States
    @State private var scanLineOffset: CGFloat = -110
    @State private var auraPulse: CGFloat = 1.0
    @State private var auraOpacity: Double = 0.85
    
    public init(
        scanMode: Binding<ScanMode>,
        isFlashlightOn: Binding<Bool>,
        permissionStatus: CameraPermissionStatus = .notDetermined,
        sessionState: CameraSessionState = .idle,
        isCameraHardwareAvailable: Bool = false,
        isSessionRunning: Bool = false,
        hasTorch: Bool = false,
        previewSession: AVCaptureSession? = nil,
        onToggleTorch: ((Bool) -> Void)? = nil,
        onTriggerScan: @escaping () -> Void
    ) {
        self._scanMode = scanMode
        self._isFlashlightOn = isFlashlightOn
        self.permissionStatus = permissionStatus
        self.sessionState = sessionState
        self.isCameraHardwareAvailable = isCameraHardwareAvailable
        self.isSessionRunning = isSessionRunning
        self.hasTorch = hasTorch
        self.previewSession = previewSession
        self.onToggleTorch = onToggleTorch
        self.onTriggerScan = onTriggerScan
    }

    private var showsLivePreview: Bool {
        permissionStatus == .authorized && sessionState == .running && isCameraHardwareAvailable && previewSession != nil
    }

    private var statusBadgeTitle: String {
        switch permissionStatus {
        case .notDetermined:
            return scanMode == .ingredients ? "Ready for Ingredients" : "Ready for Barcode"
        case .authorized:
            switch sessionState {
            case .running:
                return isSessionRunning ? "Live Camera Ready" : "Starting Camera..."
            case .starting, .idle:
                return "Starting Camera..."
            case .unavailable:
                return "Camera Unavailable"
            }
        case .denied:
            return "Camera Access Denied"
        case .restricted:
            return "Camera Restricted"
        }
    }

    private var statusHintText: String {
        switch permissionStatus {
        case .notDetermined:
            return "Tap to allow camera access"
        case .authorized:
            switch sessionState {
            case .running:
                return scanMode.usesBarcodeRecognition ? "Center barcode in frame" : "Tap to capture label photo"
            case .starting, .idle:
                return "Preparing live camera preview"
            case .unavailable:
                return "Use Upload Image below"
            }
        case .denied:
            return "Open Settings or upload a photo"
        case .restricted:
            return "Upload a photo below instead"
        }
    }
    
    public var body: some View {
        ZStack {
            // 1. Organic Ambient Glow Halo
            ZStack {
                Circle()
                    .fill(
                        AngularGradient(
                            gradient: Gradient(colors: [
                                Color(red: 0.49, green: 0.51, blue: 0.74).opacity(0.45),
                                Color(red: 0.64, green: 0.73, blue: 0.56).opacity(0.40),
                                Color(red: 1.00, green: 0.79, blue: 0.61).opacity(0.45),
                                Color(red: 0.87, green: 0.85, blue: 0.96).opacity(0.50),
                                Color(red: 0.49, green: 0.51, blue: 0.74).opacity(0.45)
                            ]),
                            center: .center
                        )
                    )
                    .frame(width: 310, height: 310)
                    .blur(radius: 28)
                    .scaleEffect(auraPulse)
                    .opacity(auraOpacity)
                
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color(red: 0.94, green: 0.66, blue: 0.73).opacity(0.35),
                                Color(red: 0.49, green: 0.51, blue: 0.74).opacity(0.20),
                                Color.clear
                            ],
                            center: .center,
                            startRadius: 40,
                            endRadius: 155
                        )
                    )
                    .frame(width: 290, height: 290)
                    .blur(radius: 20)
            }
            
            // 2. Viewfinder Frosted Squircle Frame / Live Camera Preview
            ZStack {
                if showsLivePreview, let previewSession {
                    CameraPreviewView(session: previewSession)
                        .frame(width: 260, height: 260)
                        .clipped()
                        .overlay(
                            LinearGradient(
                                colors: [
                                    Color.black.opacity(0.18),
                                    Color.clear,
                                    Color.black.opacity(0.28)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                } else {
                    RoundedRectangle(cornerRadius: 32, style: .continuous)
                        .fill(Color.white.opacity(0.96))
                        .frame(width: 260, height: 260)
                        .shadow(color: Color(red: 0.10, green: 0.09, blue: 0.16).opacity(0.08), radius: 18, x: 0, y: 10)
                        .overlay(
                            RoundedRectangle(cornerRadius: 32, style: .continuous)
                                .stroke(
                                    LinearGradient(
                                        colors: [
                                            Color.white,
                                            Color(red: 0.85, green: 0.81, blue: 0.94).opacity(0.6),
                                            Color.white.opacity(0.8)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: 1.5
                                )
                        )
                }
                
                // 3. Target Silhouette or Status Overlay inside frame
                if showsLivePreview {
                    VStack {
                        Spacer()
                        HStack(spacing: 6) {
                            Circle()
                                .fill(Color(red: 0.42, green: 0.69, blue: 0.38))
                                .frame(width: 6, height: 6)
                            Text(statusHintText)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color.white)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.55))
                        .clipShape(Capsule())
                        .padding(.bottom, 16)
                    }
                } else {
                    VStack(spacing: 12) {
                        ZStack {
                            if permissionStatus == .denied || permissionStatus == .restricted {
                                Circle()
                                    .fill(Color(red: 0.99, green: 0.89, blue: 0.93))
                                    .frame(width: 72, height: 72)
                                Image(systemName: "camera.fill")
                                    .font(.system(size: 26, weight: .semibold))
                                    .foregroundStyle(Color(red: 0.43, green: 0.07, blue: 0.17))
                                    .overlay(
                                        Image(systemName: "line.diagonal")
                                            .font(.system(size: 32, weight: .bold))
                                            .foregroundStyle(Color(red: 0.43, green: 0.07, blue: 0.17))
                                    )
                            } else {
                                VStack(spacing: 2) {
                                    RoundedRectangle(cornerRadius: 3)
                                        .stroke(Color(red: 0.49, green: 0.51, blue: 0.74).opacity(0.30), lineWidth: 1.5)
                                        .frame(width: 22, height: 16)
                                    Rectangle()
                                        .fill(Color(red: 0.49, green: 0.51, blue: 0.74).opacity(0.25))
                                        .frame(width: 12, height: 6)
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(Color(red: 0.49, green: 0.51, blue: 0.74).opacity(0.30), lineWidth: 1.5)
                                        .frame(width: 48, height: 64)
                                        .overlay(
                                            VStack(spacing: 4) {
                                                Capsule()
                                                    .fill(Color(red: 0.49, green: 0.51, blue: 0.74).opacity(0.20))
                                                    .frame(width: 28, height: 2.5)
                                                Capsule()
                                                    .fill(Color(red: 0.49, green: 0.51, blue: 0.74).opacity(0.15))
                                                    .frame(width: 20, height: 2)
                                                Capsule()
                                                    .fill(Color(red: 0.49, green: 0.51, blue: 0.74).opacity(0.15))
                                                    .frame(width: 24, height: 2)
                                            }
                                        )
                                }
                            }
                        }
                        .frame(height: 90)
                        
                        HStack(spacing: 6) {
                            Circle()
                                .fill(permissionStatus == .denied || permissionStatus == .restricted
                                      ? Color(red: 0.80, green: 0.25, blue: 0.30)
                                      : Color(red: 0.42, green: 0.69, blue: 0.38))
                                .frame(width: 6, height: 6)
                                .shadow(color: Color(red: 0.42, green: 0.69, blue: 0.38).opacity(0.6), radius: 3)
                            
                            Text(statusBadgeTitle)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Color(red: 0.38, green: 0.33, blue: 0.47))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color(red: 0.97, green: 0.95, blue: 0.93))
                        .clipShape(Capsule())
                        
                        Text(statusHintText)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(Color(red: 0.55, green: 0.50, blue: 0.65))
                    }
                }
                
                // 4. Precision Corner Reticle Brackets
                Group {
                    ReticleCornerShape(corner: .topLeft, length: 28, cornerRadius: 8)
                        .stroke(Color(red: 0.10, green: 0.09, blue: 0.16).opacity(0.75), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                        .frame(width: 28, height: 28)
                        .position(x: 24, y: 24)
                    
                    ReticleCornerShape(corner: .topRight, length: 28, cornerRadius: 8)
                        .stroke(Color(red: 0.10, green: 0.09, blue: 0.16).opacity(0.75), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                        .frame(width: 28, height: 28)
                        .position(x: 236, y: 24)
                    
                    ReticleCornerShape(corner: .bottomLeft, length: 28, cornerRadius: 8)
                        .stroke(Color(red: 0.10, green: 0.09, blue: 0.16).opacity(0.75), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                        .frame(width: 28, height: 28)
                        .position(x: 24, y: 236)
                    
                    ReticleCornerShape(corner: .bottomRight, length: 28, cornerRadius: 8)
                        .stroke(Color(red: 0.10, green: 0.09, blue: 0.16).opacity(0.75), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                        .frame(width: 28, height: 28)
                        .position(x: 236, y: 236)
                }
                
                // 5. Dynamic Animated Scanning Beam
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [Color.clear, Color(red: 0.49, green: 0.51, blue: 0.74).opacity(0.18)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(width: 200, height: 18)
                    
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.49, green: 0.51, blue: 0.74),
                                    Color(red: 0.50, green: 0.75, blue: 0.65),
                                    Color(red: 1.00, green: 0.79, blue: 0.61)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: 210, height: 3.5)
                        .shadow(color: Color(red: 0.49, green: 0.51, blue: 0.74).opacity(0.6), radius: 6, x: 0, y: 0)
                    
                    LinearGradient(
                        colors: [Color(red: 0.49, green: 0.51, blue: 0.74).opacity(0.18), Color.clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(width: 200, height: 18)
                }
                .offset(y: scanLineOffset)
                .clipped()
                
                // 6. Interactive Flashlight & Focus Controls
                VStack {
                    HStack {
                        Button(action: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isFlashlightOn.toggle()
                                onToggleTorch?(isFlashlightOn)
                            }
                        }) {
                            ZStack {
                                Circle()
                                    .fill(isFlashlightOn ? Color(red: 0.44, green: 0.31, blue: 0.22) : Color.white.opacity(0.85))
                                    .frame(width: 32, height: 32)
                                    .shadow(color: Color.black.opacity(0.08), radius: 3)
                                
                                Image(systemName: isFlashlightOn ? "flashlight.on.fill" : "flashlight.off.fill")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(isFlashlightOn ? Color.white : Color(red: 0.44, green: 0.31, blue: 0.22))
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(showsLivePreview && !hasTorch)
                        .opacity(showsLivePreview && !hasTorch ? 0.45 : 1.0)
                        .accessibilityLabel(isFlashlightOn ? "Turn off flashlight" : "Turn on flashlight")
                        .padding(.leading, 18)
                        .padding(.top, 18)
                        
                        Spacer()
                        
                        HStack(spacing: 4) {
                            Image(systemName: scanMode.iconName)
                                .font(.system(size: 11, weight: .semibold))
                            Text(scanMode.rawValue)
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(Color(red: 0.44, green: 0.31, blue: 0.22))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(red: 0.97, green: 0.95, blue: 0.93))
                        .clipShape(Capsule())
                        .padding(.trailing, 18)
                        .padding(.top, 18)
                    }
                    
                    Spacer()
                }
            }
            .frame(width: 260, height: 260)
            .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
            .onTapGesture {
                onTriggerScan()
            }
        }
        .frame(width: 310, height: 310)
        .onAppear {
            startAnimations()
        }
    }
    
    private func startAnimations() {
        withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) {
            scanLineOffset = 110
        }
        
        withAnimation(.easeInOut(duration: 3.0).repeatForever(autoreverses: true)) {
            auraPulse = 1.06
            auraOpacity = 1.0
        }
    }
}

// MARK: - Pro Tip Card View

public struct ScanProTipCard: View {
    @State private var currentTipIndex: Int = 0
    
    let tips: [(title: String, body: String, icon: String)] = [
        ("On-Device OCR", "Label text is extracted privately on your device with Apple Vision.", "text.viewfinder"),
        ("Clear View", "Hold bottles steady 4–6 inches away with text flat.", "viewfinder"),
        ("Even Lighting", "Tilt glossy packaging slightly to avoid glare over small text.", "sun.max")
    ]
    
    public init() {}
    
    public var body: some View {
        Button(action: {
            withAnimation(.easeInOut(duration: 0.25)) {
                currentTipIndex = (currentTipIndex + 1) % tips.count
            }
        }) {
            HStack(alignment: .top, spacing: 14) {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 1.00, green: 0.88, blue: 0.80),
                                    Color(red: 1.00, green: 0.82, blue: 0.72)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 36, height: 36)
                    
                    Image(systemName: tips[currentTipIndex].icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color(red: 0.78, green: 0.40, blue: 0.20))
                }
                
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(tips[currentTipIndex].title)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Color(red: 0.31, green: 0.34, blue: 0.56))
                        
                        Spacer()
                        
                        HStack(spacing: 4) {
                            ForEach(0..<tips.count, id: \.self) { idx in
                                Circle()
                                    .fill(idx == currentTipIndex ? Color(red: 0.44, green: 0.31, blue: 0.22) : Color(red: 0.44, green: 0.31, blue: 0.22).opacity(0.25))
                                    .frame(width: 5, height: 5)
                            }
                        }
                    }
                    
                    Text(tips[currentTipIndex].body)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(Color(red: 0.38, green: 0.33, blue: 0.47))
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                LinearGradient(
                    colors: [
                        Color(red: 1.00, green: 0.95, blue: 0.90),
                        Color(red: 0.99, green: 0.89, blue: 0.93)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color(red: 1.00, green: 0.84, blue: 0.78).opacity(0.8), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.04), radius: 4, x: 0, y: 2)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Recent Scan Card

public struct RecentScanRowCard: View {
    public let item: ScanHistoryItem
    var onTap: () -> Void
    
    public init(item: ScanHistoryItem, onTap: @escaping () -> Void) {
        self.item = item
        self.onTap = onTap
    }
    
    public var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(red: 0.87, green: 0.85, blue: 0.96))
                        .frame(width: 44, height: 44)
                    
                    Image(systemName: "sparkle.magnifyingglass")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Color(red: 0.31, green: 0.34, blue: 0.56))
                }
                
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.productName)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.16))
                        .lineLimit(1)
                    
                    Text("\(item.brand) · \(item.timeAgo)")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(Color(red: 0.38, green: 0.33, blue: 0.47))
                        .lineLimit(1)
                }
                
                Spacer()
                
                HStack(spacing: 4) {
                    Image(systemName: "circle.dashed")
                        .font(.system(size: 11, weight: .bold))
                    Text(item.safetyText)
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(Color(red: 0.38, green: 0.33, blue: 0.47))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color(red: 0.93, green: 0.91, blue: 0.88))
                .clipShape(Capsule())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color(red: 0.85, green: 0.81, blue: 0.94), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.03), radius: 3, x: 0, y: 1)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Scan Analysis Result Sheet

public struct ScanResultSheet: View {
    public static let routinePreviewTitle = "Sample · does not add to a routine"
    public static let libraryPreviewTitle = "Sample · does not save to Library"

    public let scannedTitle: String
    public let scannedBrand: String
    public let compatibilityScore: Int
    public let actives: [ScannedActiveIngredient]
    public let routineSummary: String
    public var onDismiss: () -> Void
    
    public init(
        scannedTitle: String = "Niacinamide 10% + Zinc 1%",
        scannedBrand: String = "The Ordinary",
        compatibilityScore: Int = 94,
        actives: [ScannedActiveIngredient]? = nil,
        routineSummary: String = "UI preview. This sample scan is not a compatibility result and was not saved to Library.",
        onDismiss: @escaping () -> Void
    ) {
        self.scannedTitle = scannedTitle
        self.scannedBrand = scannedBrand
        self.compatibilityScore = compatibilityScore
        self.routineSummary = routineSummary
        self.onDismiss = onDismiss
        self.actives = actives ?? [
            ScannedActiveIngredient(
                name: "Niacinamide",
                concentration: "10%",
                role: "Sebum balancer & pores",
                safetyLevel: .safe,
                compatibilityNote: "Sample ingredient line. Not a safety result."
            ),
            ScannedActiveIngredient(
                name: "Zinc PCA",
                concentration: "1%",
                role: "Anti-inflammatory & oil control",
                safetyLevel: .safe,
                compatibilityNote: "Sample ingredient line. Not a safety result."
            ),
            ScannedActiveIngredient(
                name: "Hyaluronic Acid",
                concentration: "1%",
                role: "Hydration booster",
                safetyLevel: .safe,
                compatibilityNote: "Sample ingredient line. Not a safety result."
            )
        ]
    }
    
    public var body: some View {
        NavigationStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color(red: 0.87, green: 0.85, blue: 0.96))
                                .frame(width: 52, height: 52)
                            Image(systemName: "drop.fill")
                                .font(.system(size: 22))
                                .foregroundStyle(Color(red: 0.31, green: 0.34, blue: 0.56))
                        }
                        
                        VStack(alignment: .leading, spacing: 3) {
                            Text(scannedBrand.uppercased())
                                .font(.system(size: 11, weight: .bold))
                                .tracking(0.5)
                                .foregroundStyle(Color(red: 0.44, green: 0.31, blue: 0.22))
                            
                            Text(scannedTitle)
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.16))
                        }
                        
                        Spacer()
                    }
                    .padding(16)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(Color(red: 0.85, green: 0.81, blue: 0.94), lineWidth: 1)
                    )
                    
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("UI PREVIEW")
                                .font(.system(size: 11, weight: .bold))
                                .tracking(0.5)
                                .foregroundStyle(Color(red: 0.44, green: 0.31, blue: 0.22))
                            
                            Text("Not analyzed")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.16))
                        }
                        
                        Divider()
                            .overlay(Color(red: 0.85, green: 0.81, blue: 0.94))
                        
                        HStack(spacing: 8) {
                            Image(systemName: "eye")
                                .font(.system(size: 16))
                                .foregroundStyle(Color(red: 0.38, green: 0.33, blue: 0.47))
                            Text(routineSummary)
                                .font(.system(size: 13))
                                .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.16))
                        }
                    }
                    .padding(16)
                    .background(
                        LinearGradient(
                            colors: [Color(red: 1.00, green: 0.95, blue: 0.90), Color(red: 0.99, green: 0.89, blue: 0.93)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Detected Active Ingredients (\(actives.count))")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.16))
                        
                        ForEach(actives) { active in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(active.name)
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.16))
                                    
                                    Text(active.concentration)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(Color(red: 0.31, green: 0.34, blue: 0.56))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color(red: 0.87, green: 0.85, blue: 0.96))
                                        .clipShape(Capsule())
                                    
                                    Spacer()
                                    
                                    HStack(spacing: 4) {
                                        Image(systemName: "circle.dashed")
                                            .font(.system(size: 11))
                                        Text("Sample")
                                            .font(.system(size: 11, weight: .semibold))
                                    }
                                    .foregroundStyle(Color(red: 0.38, green: 0.33, blue: 0.47))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color(red: 0.93, green: 0.91, blue: 0.88))
                                    .clipShape(Capsule())
                                }
                                
                                Text(active.role)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Color(red: 0.38, green: 0.33, blue: 0.47))
                                
                                Text(active.compatibilityNote)
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.16).opacity(0.8))
                            }
                            .padding(14)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(Color(red: 0.85, green: 0.81, blue: 0.94), lineWidth: 1)
                            )
                        }
                    }
                    
                    VStack(spacing: 12) {
                        Button(action: {}) {
                            HStack {
                                Image(systemName: "plus.circle")
                                    .font(.system(size: 16, weight: .semibold))
                                Text(Self.routinePreviewTitle)
                                    .font(.system(size: 15, weight: .semibold))
                            }
                            .foregroundStyle(Color.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                            .background(Color(red: 0.44, green: 0.31, blue: 0.22))
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(true)
                        .accessibilityIdentifier("sample-scan-does-not-add")
                        
                        Button(action: {}) {
                            HStack {
                                Image(systemName: "bookmark")
                                    .font(.system(size: 16, weight: .semibold))
                                Text(Self.libraryPreviewTitle)
                                    .font(.system(size: 15, weight: .semibold))
                            }
                            .foregroundStyle(Color(red: 0.31, green: 0.34, blue: 0.56))
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(Color(red: 0.85, green: 0.81, blue: 0.94), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(true)
                        .accessibilityIdentifier("sample-scan-does-not-save")
                    }
                    .padding(.top, 8)
                }
                .padding(24)
            }
            .background(Color(red: 0.97, green: 0.95, blue: 0.93))
            .navigationTitle("Sample scan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onDismiss()
                    }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color(red: 0.44, green: 0.31, blue: 0.22))
                }
            }
        }
    }
}

// MARK: - Main ScanView

public struct ScanView: View {
    public var showsTabBar: Bool
    public var onScanOutput: ((LabelScanOutput) -> Void)?
    public var onSelectTab: ((Int) -> Void)?

    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    private let externalScanner: LabelScannerCoordinator?
    @StateObject private var ownedScanner = LabelScannerCoordinator()
    @StateObject private var cameraController: CameraCaptureController

    // State Variables
    @State private var screenState: ScanScreenState
    @State private var scanMode: ScanMode = .ingredients
    @State private var isFlashlightOn: Bool = false
    @State private var selectedProductDetail: ProductDetailItem?
    @State private var extractedOutput: LabelScanOutput?
    @State private var errorDetailMessage: String?
    @State private var errorReviewText: String?
    @State private var inlineStatusBanner: String?
    @State private var barcodeScanFeedback: String?
    @State private var copiedExtractedText: Bool = false
    @State private var showIngredientReview: Bool = false
    @State private var barcodeNoDetectionTask: Task<Void, Never>?
    @StateObject private var barcodeLookupAttempt = BarcodeLookupAttempt()
    
    // Photo Picker State
    @State private var selectedPickerItem: PhotosPickerItem?
    
    public init(
        initialState: ScanScreenState = .viewfinder,
        showsTabBar: Bool = false,
        scanner: LabelScannerCoordinator? = nil,
        cameraController: CameraCaptureController? = nil,
        onScanOutput: ((LabelScanOutput) -> Void)? = nil,
        onSelectTab: ((Int) -> Void)? = nil
    ) {
        self._screenState = State(initialValue: initialState)
        self.showsTabBar = showsTabBar
        self.externalScanner = scanner
        self._cameraController = StateObject(wrappedValue: cameraController ?? CameraCaptureController())
        self.onScanOutput = onScanOutput
        self.onSelectTab = onSelectTab
    }

    private var activeScanner: LabelScannerCoordinator {
        externalScanner ?? ownedScanner
    }

    public var body: some View {
        VStack(spacing: 0) {
            ZStack {
                switch screenState {
                case .viewfinder:
                    viewfinderContentView
                        .transition(.opacity)
                case .extracting:
                    ScanExtractingView()
                        .transition(.opacity)
                case .extracted:
                    if let output = extractedOutput ?? activeScanner.latestOutput {
                        ScanExtractedResultView(
                            output: output,
                            copied: copiedExtractedText,
                            onCopyText: {
                                UIPasteboard.general.string = output.rawText
                                copiedExtractedText = true
                            },
                            onReviewIngredients: {
                                showIngredientReview = true
                            },
                            onScanAnother: {
                                returnToViewfinder()
                            }
                        )
                        .transition(.opacity)
                    } else {
                        viewfinderContentView
                    }
                case .loading:
                    ScanLoadingView(
                        targetProgress: 0.82,
                        showsTabBar: false,
                        onSelectTab: onSelectTab,
                        onComplete: {
                            withAnimation(.easeInOut(duration: 0.35)) {
                                screenState = .saved
                            }
                        }
                    )
                    .transition(.opacity)
                case .saved:
                    ScanSavedView(
                        productTitle: "Vitamin C Serum",
                        brand: "CeraVe",
                        showsTabBar: false,
                        onSelectTab: onSelectTab,
                        onViewProductDetail: {
                            selectedProductDetail = ProductDatabase.shared.detail(forTitle: "Vitamin C Serum")
                        },
                        onScanAnother: {
                            returnToViewfinder()
                        }
                    )
                    .transition(.opacity)
                case .unableToReadLabel:
                    ScanErrorView(
                        errorType: .unableToReadLabel,
                        detailMessage: errorDetailMessage,
                        capturedTextForReview: errorReviewText,
                        showsTabBar: false,
                        onTryAgain: {
                            returnToViewfinder()
                        },
                        onSecondaryAction: {
                            returnToViewfinder()
                        },
                        onSelectPhoto: { item in
                            handlePickedPhoto(item)
                        },
                        onDismiss: {
                            returnToViewfinder()
                        },
                        onSelectTab: onSelectTab
                    )
                    .transition(.opacity)
                case .unableToReadBarcode:
                    ScanErrorView(
                        errorType: .unableToReadBarcode,
                        detailMessage: errorDetailMessage,
                        showsTabBar: false,
                        onTryAgain: {
                            returnToViewfinder()
                        },
                        onSecondaryAction: {
                            scanMode = .ingredients
                            returnToViewfinder()
                        },
                        onDismiss: {
                            returnToViewfinder()
                        },
                        onSelectTab: onSelectTab
                    )
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            
            // Standalone Bottom Tab Bar if requested
            if showsTabBar {
                scanTabBar
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.97, green: 0.95, blue: 0.93))
        .onAppear {
            cameraController.refreshPermissionStatus(startPreviewIfAuthorized: screenState == .viewfinder)
            syncBarcodeDetectionMode()
        }
        .onDisappear {
            barcodeNoDetectionTask?.cancel()
            barcodeLookupAttempt.reset()
            Task { _ = await cameraController.setBarcodeDetectionEnabled(false) }
            cameraController.stopSession()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                cameraController.refreshPermissionStatus(startPreviewIfAuthorized: screenState == .viewfinder)
                syncBarcodeDetectionMode()
            } else if newPhase == .background {
                barcodeNoDetectionTask?.cancel()
                Task { _ = await cameraController.setBarcodeDetectionEnabled(false) }
                cameraController.stopSession()
            }
        }
        .onChange(of: screenState) { _, newState in
            if newState == .viewfinder {
                cameraController.refreshPermissionStatus(startPreviewIfAuthorized: true)
                syncBarcodeDetectionMode()
            } else {
                barcodeNoDetectionTask?.cancel()
                Task { _ = await cameraController.setBarcodeDetectionEnabled(false) }
                cameraController.stopSession()
            }
        }
        .onChange(of: scanMode) { _, _ in
            barcodeNoDetectionTask?.cancel()
            barcodeLookupAttempt.reset()
            barcodeScanFeedback = nil
            inlineStatusBanner = nil
            syncBarcodeDetectionMode()
        }
        .sheet(isPresented: $showIngredientReview) {
            if let output = extractedOutput ?? activeScanner.latestOutput,
               let draft = ManualProductDraft.fromScan(output) {
                ManualProductEntryView(prefill: draft, onSaved: productSavedFromScan)
            }
        }
        .sheet(item: $selectedProductDetail) { product in
            ProductDetailView(
                product: product,
                backTitle: "Scan",
                showsTabBar: false,
                fullScreenFrame: false,
                onBack: {
                    selectedProductDetail = nil
                }
            )
        }
        .onChange(of: selectedPickerItem) { _, newItem in
            guard let newItem else { return }
            handlePickedPhoto(newItem)
        }
    }
    
    // MARK: - Viewfinder Content
    private var viewfinderContentView: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                headerSection
                modeSelectorSection
                
                VStack(spacing: 0) {
                    AestheticScannerViewfinder(
                        scanMode: $scanMode,
                        isFlashlightOn: $isFlashlightOn,
                        permissionStatus: cameraController.permissionStatus,
                        sessionState: cameraController.sessionState,
                        isCameraHardwareAvailable: cameraController.isCameraHardwareAvailable,
                        isSessionRunning: cameraController.isSessionRunning,
                        hasTorch: cameraController.hasTorch,
                        previewSession: cameraController.previewSession,
                        onToggleTorch: { enabled in
                            cameraController.setTorch(enabled: enabled)
                        },
                        onTriggerScan: {
                            triggerScanAction()
                        }
                    )
                }
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("scan.sharedViewfinder")
                .padding(.vertical, 6)

                if cameraController.permissionStatus == .denied || cameraController.permissionStatus == .restricted {
                    cameraPermissionRecoveryCard
                } else if scanMode.usesBarcodeRecognition {
                    barcodeStatusCard
                } else if let inlineStatusBanner {
                    inlineNoticeCard(message: inlineStatusBanner)
                } else if cameraController.permissionStatus == .authorized && cameraController.sessionState == .unavailable {
                    inlineNoticeCard(message: LabelScanError.cameraUnavailable.nextStepDescription)
                }
                
                actionButtonsSection
                ScanProTipCard()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 24)
            .padding(.bottom, showsTabBar ? 24 : 36)
            .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    // MARK: - 1. Header Section
    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center) {
                Text("Scan")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.16))
                    .lineLimit(1)
                
                Spacer()
                
                Text("Aesthelity")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color(red: 0.44, green: 0.31, blue: 0.22))
                    .lineLimit(1)
            }
            
            Text("Ingredient label capture")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.16))
                .padding(.top, 2)
            
            Text("Photograph an ingredient list or upload a label photo to extract text on your device.")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Color(red: 0.38, green: 0.33, blue: 0.47))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    
    // MARK: - 2. Scan Mode Selector
    private var modeSelectorSection: some View {
        HStack(spacing: 8) {
            ForEach(ScanMode.allCases) { mode in
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        scanMode = mode
                        inlineStatusBanner = nil
                    }
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: mode.iconName)
                            .font(.system(size: 13, weight: .medium))
                        Text(mode.rawValue)
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(scanMode == mode ? Color(red: 0.97, green: 0.95, blue: 0.93) : Color(red: 0.38, green: 0.33, blue: 0.47))
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .background(scanMode == mode ? Color(red: 0.44, green: 0.31, blue: 0.22) : Color.white)
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .stroke(Color(red: 0.85, green: 0.81, blue: 0.94), lineWidth: scanMode == mode ? 0 : 1)
                    )
                    .shadow(color: scanMode == mode ? Color.black.opacity(0.08) : Color.clear, radius: 3, x: 0, y: 2)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("scan.mode.\(mode.id.lowercased())")
            }
        }
        .padding(4)
        .background(Color(red: 0.92, green: 0.90, blue: 0.88).opacity(0.5))
        .clipShape(Capsule())
        .accessibilityIdentifier("scan.modeSelector")
    }
    
    // MARK: - 4. Action Buttons Section
    private var primaryScanButtonTitle: String {
        if scanMode == .barcode {
            return "Scan Barcode"
        }
        switch cameraController.permissionStatus {
        case .notDetermined:
            return "Enable Camera"
        case .authorized:
            if cameraController.isCapturingPhoto {
                return "Capturing..."
            }
            switch cameraController.sessionState {
            case .running:
                return "Capture Label"
            case .starting, .idle:
                return "Starting Camera..."
            case .unavailable:
                return "Camera Unavailable"
            }
        case .denied:
            return "Open Camera Settings"
        case .restricted:
            return "Camera Restricted"
        }
    }

    private var isPrimaryScanButtonDisabled: Bool {
        if cameraController.isCapturingPhoto {
            return true
        }
        if scanMode.usesBarcodeRecognition {
            return barcodeLookupAttempt.state == .lookingUp
        }
        guard scanMode == .ingredients else { return false }
        switch cameraController.permissionStatus {
        case .restricted:
            return true
        case .authorized:
            return cameraController.sessionState != .running
        case .notDetermined, .denied:
            return false
        }
    }

    private var actionButtonsSection: some View {
        VStack(spacing: 12) {
            // Button 1: Capture / Enable Camera / Open Settings
            Button(action: {
                triggerScanAction()
            }) {
                HStack(spacing: 10) {
                    Image(systemName: cameraController.permissionStatus == .denied ? "gearshape" : "camera.viewfinder")
                        .font(.system(size: 18, weight: .semibold))
                    Text(primaryScanButtonTitle)
                        .font(.system(size: 16, weight: .semibold))
                }
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(
                    LinearGradient(
                        colors: [
                            Color(red: 0.47, green: 0.33, blue: 0.24),
                            Color(red: 0.40, green: 0.28, blue: 0.20)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .clipShape(Capsule())
                .shadow(color: Color(red: 0.44, green: 0.31, blue: 0.22).opacity(0.25), radius: 6, x: 0, y: 3)
            }
            .buttonStyle(.plain)
            .disabled(isPrimaryScanButtonDisabled)
            .opacity(isPrimaryScanButtonDisabled ? 0.55 : 1.0)
            .accessibilityIdentifier("scan.captureButton")
            .contextMenu {
                Button("Simulate: Unable to Read Label") {
                    presentUnreadableLabel(error: .noTextDetected)
                }
                Button("Simulate: Unable to Read Barcode") {
                    barcodeLookupAttempt.reset()
                    barcodeScanFeedback = "No barcode detected. Center the full barcode in the frame and try again."
                }
            }
            
            // Button 2: Upload Image (Periwinkle Pill with PhotosPicker)
            PhotosPicker(selection: $selectedPickerItem, matching: .images) {
                HStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 17, weight: .medium))
                    Text("Upload Image")
                        .font(.system(size: 16, weight: .semibold))
                }
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(
                    LinearGradient(
                        colors: [
                            Color(red: 0.52, green: 0.54, blue: 0.77),
                            Color(red: 0.46, green: 0.48, blue: 0.71)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .clipShape(Capsule())
                .shadow(color: Color(red: 0.49, green: 0.51, blue: 0.74).opacity(0.28), radius: 6, x: 0, y: 3)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("scan.uploadButton")
        }
    }

    // MARK: - Permission & Status Cards

    private var cameraPermissionRecoveryCard: some View {
        let isRestricted = cameraController.permissionStatus == .restricted
        let scanError: LabelScanError = isRestricted ? .cameraPermissionRestricted : .cameraPermissionDenied

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "camera.badge.ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(red: 0.43, green: 0.07, blue: 0.17))

                Text(scanMode.usesBarcodeRecognition
                     ? (isRestricted ? "Camera access is restricted." : "Camera access is denied.")
                     : (scanError.errorDescription ?? "Camera access unavailable."))
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.16))
            }

            Text(scanMode.usesBarcodeRecognition
                 ? (isRestricted
                    ? "Barcode scanning is unavailable while camera access is restricted."
                    : "Enable Camera access in Settings to scan a product barcode.")
                 : scanError.nextStepDescription)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Color(red: 0.38, green: 0.33, blue: 0.47))
                .lineSpacing(2)

            if !isRestricted {
                Button("Open Settings") {
                    openAppSettings()
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(red: 0.44, green: 0.31, blue: 0.22))
                .accessibilityIdentifier("scan.openSettingsButton")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color(red: 0.93, green: 0.65, blue: 0.72), lineWidth: 1)
        )
        .accessibilityIdentifier("scan.permissionRecoveryCard")
    }

    private func inlineNoticeCard(message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color(red: 0.31, green: 0.34, blue: 0.56))
            Text(message)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Color(red: 0.38, green: 0.33, blue: 0.47))
                .lineSpacing(2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color(red: 0.85, green: 0.81, blue: 0.94), lineWidth: 1)
        )
    }

    // MARK: - Capture & OCR Actions

    private func triggerScanAction() {
        inlineStatusBanner = nil
        errorDetailMessage = nil

        if scanMode.usesBarcodeRecognition {
            beginBarcodeScan()
            return
        }

        Task {
            switch cameraController.permissionStatus {
            case .notDetermined:
                _ = await cameraController.requestPermissionAndStartIfNeeded()
            case .denied:
                openAppSettings()
            case .restricted:
                inlineStatusBanner = LabelScanError.cameraPermissionRestricted.nextStepDescription
            case .authorized:
                switch cameraController.sessionState {
                case .running:
                    await captureAndExtractFromCamera()
                case .starting, .idle:
                    await cameraController.startSession()
                case .unavailable:
                    inlineStatusBanner = LabelScanError.cameraUnavailable.nextStepDescription
                }
            }
        }
    }

    private func beginBarcodeScan() {
        barcodeNoDetectionTask?.cancel()
        barcodeLookupAttempt.reset()
        barcodeScanFeedback = nil

        Task {
            switch cameraController.permissionStatus {
            case .notDetermined:
                _ = await cameraController.requestPermissionAndStartIfNeeded()
            case .denied:
                openAppSettings()
                return
            case .restricted:
                barcodeScanFeedback = "Camera access is restricted, so a barcode cannot be scanned."
                return
            case .authorized:
                break
            }

            guard cameraController.permissionStatus == .authorized else { return }
            if cameraController.sessionState != .running {
                await cameraController.startSession()
            }
            guard cameraController.sessionState == .running else {
                barcodeScanFeedback = LabelScanError.cameraUnavailable.nextStepDescription
                return
            }

            let supported = await cameraController.setBarcodeDetectionEnabled(true) { [weak controller = cameraController] value in
                guard let controller, controller.isSessionRunning else { return }
                handleDetectedBarcode(value)
            }
            guard supported else {
                barcodeScanFeedback = "Barcode scanning is unavailable on this camera. Switch to Ingredients mode to scan the label."
                return
            }
            startNoBarcodeDetectionTimer()
        }
    }

    private func syncBarcodeDetectionMode() {
        let shouldScan = scanMode.usesBarcodeRecognition
            && screenState == .viewfinder
            && scenePhase == .active
        Task {
            let supported = await cameraController.setBarcodeDetectionEnabled(shouldScan) { [weak controller = cameraController] value in
                guard let controller, controller.isSessionRunning else { return }
                handleDetectedBarcode(value)
            }
            if shouldScan, cameraController.sessionState == .running, !supported {
                barcodeScanFeedback = "Barcode scanning is unavailable on this camera. Switch to Ingredients mode to scan the label."
            }
        }
    }

    private func handleDetectedBarcode(_ value: String) {
        guard scanMode.usesBarcodeRecognition, screenState == .viewfinder else { return }
        barcodeNoDetectionTask?.cancel()
        barcodeScanFeedback = nil
        _ = barcodeLookupAttempt.submit(value)
    }

    private func startNoBarcodeDetectionTimer() {
        barcodeNoDetectionTask?.cancel()
        barcodeNoDetectionTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled, barcodeLookupAttempt.state == .ready else { return }
            barcodeScanFeedback = "No barcode detected. Center the full barcode in the frame, hold steady, and try again."
        }
    }

    @ViewBuilder
    private var barcodeStatusCard: some View {
        switch barcodeLookupAttempt.state {
        case .ready:
            if let barcodeScanFeedback {
                inlineNoticeCard(message: barcodeScanFeedback)
            } else if let inlineStatusBanner {
                inlineNoticeCard(message: inlineStatusBanner)
            } else if cameraController.permissionStatus == .authorized && cameraController.sessionState == .unavailable {
                inlineNoticeCard(message: LabelScanError.cameraUnavailable.nextStepDescription)
            }
        case .lookingUp:
            inlineNoticeCard(message: "Barcode detected. Looking up the matching product…")
        case .invalid:
            inlineNoticeCard(message: "The detected barcode is not a valid retail code. Center the printed digits and try again.")
        case .unavailable(let message):
            inlineNoticeCard(message: message)
        case .result(.missing):
            inlineNoticeCard(message: "No product matched this barcode. Scan the ingredient label or try another product.")
        case .result(.ambiguous):
            inlineNoticeCard(message: "This barcode matches more than one catalog record. Scan the ingredient label to identify the product.")
        case .result(.product(let product)):
            barcodeProductMatchCard(product)
        }
    }

    private func barcodeProductMatchCard(_ product: DemoProduct) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Product found")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.16))
                .accessibilityIdentifier("barcode.productMatch")
            Text(product.name)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.16))
                .accessibilityIdentifier("barcode.productName")
            Text(product.brand)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Color(red: 0.38, green: 0.33, blue: 0.47))
            if product.ingredientListStatus == .complete {
                Text("The catalog has a complete ingredient list. Compare it with your package.")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(Color(red: 0.38, green: 0.33, blue: 0.47))
            } else {
                Text("Ingredient coverage is incomplete. Switch to Ingredients mode to scan the package label.")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(Color(red: 0.38, green: 0.33, blue: 0.47))
            }
            Button {
                selectedProductDetail = ProductDatabase.shared.detail(forDemoProduct: product)
            } label: {
                Text("View product")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Color(red: 0.50, green: 0.51, blue: 0.73))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("barcode.viewProduct")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color(red: 0.85, green: 0.81, blue: 0.94), lineWidth: 1)
        )
    }

    private func captureAndExtractFromCamera() async {
        do {
            let photoData = try await cameraController.capturePhoto()
            withAnimation(.easeInOut(duration: 0.25)) {
                screenState = .extracting
            }
            await runExtraction(on: photoData, source: .camera)
        } catch let scanError as LabelScanError {
            if scanError == .cameraUnavailable {
                inlineStatusBanner = scanError.nextStepDescription
            } else {
                presentUnreadableLabel(error: scanError)
            }
        } catch {
            presentUnreadableLabel(error: .captureFailed(error.localizedDescription))
        }
    }

    private func handlePickedPhoto(_ item: PhotosPickerItem) {
        selectedPickerItem = nil
        inlineStatusBanner = nil
        errorDetailMessage = nil
        errorReviewText = nil

        withAnimation(.easeInOut(duration: 0.25)) {
            screenState = .extracting
        }

        Task {
            do {
                guard let data = try await item.loadTransferable(type: Data.self), !data.isEmpty else {
                    presentUnreadableLabel(error: .unreadableImage)
                    return
                }
                await runExtraction(on: data, source: .photoLibrary)
            } catch {
                presentUnreadableLabel(error: .unreadableImage)
            }
        }
    }

    private func runExtraction(on data: Data, source: ScanCaptureSource) async {
        let result = await activeScanner.extractLabelText(from: data, source: source)
        switch result {
        case .success(let output):
            extractedOutput = output
            errorReviewText = nil
            copiedExtractedText = false
            onScanOutput?(output)
            withAnimation(.easeInOut(duration: 0.3)) {
                screenState = .extracted
            }
        case .failure(let error):
            presentUnreadableLabel(error: error)
        }
    }

    private func presentUnreadableLabel(error: LabelScanError) {
        let base = error.errorDescription ?? "Unable to read the ingredient label."
        errorDetailMessage = "\(base) \(error.nextStepDescription)"
        if case .noIngredientsDetected(let rawText) = error {
            errorReviewText = rawText
        } else {
            errorReviewText = nil
        }
        withAnimation(.easeInOut(duration: 0.3)) {
            screenState = .unableToReadLabel
        }
    }

    /// The scanned product was reviewed and saved: clear the scan and say where to find it.
    private func productSavedFromScan() {
        extractedOutput = nil
        activeScanner.clearCurrentResult()
        returnToViewfinder()
        inlineStatusBanner = "Product saved to your manual products in the Library."
    }

    private func returnToViewfinder() {
        errorDetailMessage = nil
        errorReviewText = nil
        inlineStatusBanner = nil
        copiedExtractedText = false
        withAnimation(.easeInOut(duration: 0.3)) {
            screenState = .viewfinder
        }
    }

    private func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }
    
    // MARK: - Bottom Tab Bar (for Standalone / Previews)
    private var scanTabBar: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 0) {
                tabButton(title: "Home", systemImage: "house", isSelected: false, index: 0)
                tabButton(title: "Library", systemImage: "books.vertical", isSelected: false, index: 1)
                
                Button(action: {
                    onSelectTab?(2)
                }) {
                    VStack(spacing: 4) {
                        ZStack {
                            Circle()
                                .fill(Color(red: 0.49, green: 0.51, blue: 0.74))
                                .frame(width: 56, height: 56)
                                .shadow(color: Color.black.opacity(0.15), radius: 4, x: 0, y: 2)
                            
                            Image(systemName: "barcode.viewfinder")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.16))
                        }
                        
                        Text("Scan")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color(red: 0.31, green: 0.34, blue: 0.56))
                        
                        Capsule()
                            .fill(Color(red: 0.31, green: 0.34, blue: 0.56))
                            .frame(width: 16, height: 4)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 88)
                    .padding(.bottom, 4)
                }
                .buttonStyle(.plain)
                
                tabButton(title: "Explore", systemImage: "magnifyingglass", isSelected: false, index: 3)
                tabButton(title: "Profile", systemImage: "person", isSelected: false, index: 4)
            }
            .frame(height: 72)
            
            Color.clear
                .frame(height: 34)
        }
        .frame(height: 106)
        .frame(maxWidth: .infinity)
        .background(Color(red: 0.97, green: 0.95, blue: 0.93))
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundStyle(Color(red: 0.85, green: 0.81, blue: 0.94)),
            alignment: .top
        )
    }
    
    private func tabButton(title: String, systemImage: String, isSelected: Bool, index: Int) -> some View {
        Button(action: { onSelectTab?(index) }) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 20))
                    .foregroundStyle(isSelected ? Color(red: 0.31, green: 0.34, blue: 0.56) : Color(red: 0.44, green: 0.31, blue: 0.22))
                    .frame(width: 24, height: 24)
                
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isSelected ? Color(red: 0.31, green: 0.34, blue: 0.56) : Color(red: 0.44, green: 0.31, blue: 0.22))
                
                if isSelected {
                    Capsule()
                        .fill(Color(red: 0.31, green: 0.34, blue: 0.56))
                        .frame(width: 16, height: 4)
                } else {
                    Color.clear
                        .frame(width: 16, height: 4)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 72)
            .padding(.top, 10)
            .padding(.bottom, 8)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - On-Device OCR Progress & Result Views

private struct ScanExtractingView: View {
    var body: some View {
        VStack(spacing: 18) {
            Spacer()

            ZStack {
                Circle()
                    .fill(Color(red: 0.87, green: 0.85, blue: 0.96))
                    .frame(width: 84, height: 84)
                ProgressView()
                    .controlSize(.large)
                    .tint(Color(red: 0.44, green: 0.31, blue: 0.22))
            }

            VStack(spacing: 6) {
                Text("Reading Ingredient Label...")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.16))

                Text("Running on-device text recognition with Apple Vision.")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(Color(red: 0.38, green: 0.33, blue: 0.47))
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 32)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.97, green: 0.95, blue: 0.93))
        .accessibilityIdentifier("scan.extracting")
    }
}

private struct ScanExtractedResultView: View {
    let output: LabelScanOutput
    let copied: Bool
    let onCopyText: () -> Void
    let onReviewIngredients: () -> Void
    let onScanAnother: () -> Void

    private var sourceLabel: String {
        switch output.source {
        case .camera:
            return "Camera"
        case .photoLibrary:
            return "Photo Library"
        }
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Button(action: onScanAnother) {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 15, weight: .semibold))
                            Text("Scanner")
                                .font(.system(size: 15, weight: .medium))
                        }
                        .foregroundStyle(Color(red: 0.44, green: 0.31, blue: 0.22))
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Text("Aesthelity")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color(red: 0.44, green: 0.31, blue: 0.22))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Label Text Extracted")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.16))

                    Text("Captured via \(sourceLabel) · \(output.recognizedLines.count) line\(output.recognizedLines.count == 1 ? "" : "s") · \(output.parsedIngredientCandidates.count) ingredient candidate\(output.parsedIngredientCandidates.count == 1 ? "" : "s")")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(red: 0.38, green: 0.33, blue: 0.47))
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("INGREDIENT CANDIDATES (\(output.parsedIngredientCandidates.count))")
                        .font(.system(size: 11, weight: .bold))
                        .tracking(0.5)
                        .foregroundStyle(Color(red: 0.44, green: 0.31, blue: 0.22))

                    Text(output.parsedIngredientCandidates.joined(separator: ", "))
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.16))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("scan.extractedCandidates")
                }
                .padding(16)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color(red: 0.85, green: 0.81, blue: 0.94), lineWidth: 1)
                )

                VStack(alignment: .leading, spacing: 10) {
                    Text("FULL OCR TEXT (FOR REVIEW)")
                        .font(.system(size: 11, weight: .bold))
                        .tracking(0.5)
                        .foregroundStyle(Color(red: 0.44, green: 0.31, blue: 0.22))

                    Text(output.rawText)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.16))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("scan.extractedRawText")
                }
                .padding(16)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color(red: 0.85, green: 0.81, blue: 0.94), lineWidth: 1)
                )

                Text("Next, review the ingredients to match them to our catalog and save the product. Nothing is matched or saved until you do.")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(Color(red: 0.38, green: 0.33, blue: 0.47))

                VStack(spacing: 12) {
                    BrandPillButton("Review Ingredients", systemImage: "checklist", action: onReviewIngredients)
                        .accessibilityIdentifier("scan.reviewIngredientsButton")

                    LabeledButton(
                        "Scan Another Label",
                        systemImage: "camera.viewfinder",
                        variant: .secondary,
                        action: onScanAnother
                    )
                        .accessibilityIdentifier("scan.scanAnotherButton")

                    LabeledButton(
                        copied ? "Copied Extracted Text" : "Copy Extracted Text",
                        systemImage: copied ? "checkmark" : "doc.on.doc",
                        variant: .secondary,
                        action: onCopyText
                    )
                    .accessibilityIdentifier("scan.copyTextButton")
                }
                .padding(.top, 4)
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.97, green: 0.95, blue: 0.93))
    }
}

// MARK: - Previews

#Preview("Scan - Viewfinder") {
    ScanView(initialState: .viewfinder, showsTabBar: true)
}

#Preview("Scan - Loading State") {
    ScanView(initialState: .loading, showsTabBar: true)
}

#Preview("Scan - Saved State") {
    ScanView(initialState: .saved, showsTabBar: true)
}

#Preview("Scan - Unable to Read Label") {
    ScanView(initialState: .unableToReadLabel, showsTabBar: true)
}

#Preview("Scan - Unable to Read Barcode") {
    ScanView(initialState: .unableToReadBarcode, showsTabBar: true)
}
