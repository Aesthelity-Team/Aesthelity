//
//  CameraCaptureService.swift
//  Aesthelity
//
//  Camera authorization, AVCaptureSession lifecycle, still photo capture, and SwiftUI preview.
//

@preconcurrency import AVFoundation
import SwiftUI
import UIKit

/// Normalized camera authorization state for UI and unit tests.
public enum CameraPermissionStatus: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
    case restricted

    public init(_ status: AVAuthorizationStatus) {
        switch status {
        case .notDetermined:
            self = .notDetermined
        case .authorized:
            self = .authorized
        case .denied:
            self = .denied
        case .restricted:
            self = .restricted
        @unknown default:
            self = .denied
        }
    }
}

/// Lifecycle state of the camera capture session once permission is checked.
public enum CameraSessionState: Equatable, Sendable {
    case idle
    case starting
    case running
    case unavailable
}

/// Outcome returned after asynchronous `AVCaptureSession` setup completes.
public enum CameraSessionStartupOutcome: Equatable, Sendable {
    case running(hasTorch: Bool)
    case unavailable
}

public typealias BarcodeDetectionHandler = @MainActor @Sendable (String) -> Void

/// Abstracts `AVCaptureDevice` permission queries so permission flows can be unit-tested.
public protocol CameraAuthorizing: Sendable {
    func authorizationStatus() -> CameraPermissionStatus
    func requestAccess() async -> Bool
}

public struct AVFoundationCameraAuthorizer: CameraAuthorizing {
    public init() {}

    public func authorizationStatus() -> CameraPermissionStatus {
        CameraPermissionStatus(AVCaptureDevice.authorizationStatus(for: .video))
    }

    public func requestAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .video)
    }
}

/// Abstracts `AVCaptureSession` startup, torch, and still capture for hardware-free unit testing.
public protocol CameraSessionManaging: AnyObject {
    var previewSession: AVCaptureSession { get }
    func startSession() async -> CameraSessionStartupOutcome
    func stopSession()
    func setTorch(enabled: Bool) async -> Bool
    func capturePhoto(torchActive: Bool) async throws -> Data
    @MainActor func setBarcodeDetection(enabled: Bool, handler: BarcodeDetectionHandler?) async -> Bool
}

public extension CameraSessionManaging {
    @MainActor func setBarcodeDetection(enabled: Bool, handler: BarcodeDetectionHandler?) async -> Bool {
        false
    }
}

/// Manages camera permissions, live `AVCaptureSession` preview, torch state, and photo capture.
@MainActor
public final class CameraCaptureController: NSObject, ObservableObject {
    @Published public private(set) var permissionStatus: CameraPermissionStatus
    @Published public private(set) var sessionState: CameraSessionState = .idle
    @Published public private(set) var isSessionRunning: Bool = false
    @Published public private(set) var isCameraHardwareAvailable: Bool = false
    @Published public private(set) var isCapturingPhoto: Bool = false
    @Published public private(set) var hasTorch: Bool = false
    @Published public private(set) var isTorchOn: Bool = false
    @Published public private(set) var supportsBarcodeDetection: Bool = false

    public var previewSession: AVCaptureSession {
        sessionManager.previewSession
    }

    private let authorizer: any CameraAuthorizing
    private let sessionManager: any CameraSessionManaging
    private var activeStartTask: Task<Void, Never>?
    private var startupGeneration: UInt64 = 0
    private var barcodeDetectionEnabled = false
    private var barcodeDetectionHandler: BarcodeDetectionHandler?

    public init(
        authorizer: any CameraAuthorizing = AVFoundationCameraAuthorizer(),
        sessionManager: (any CameraSessionManaging)? = nil
    ) {
        self.authorizer = authorizer
        self.sessionManager = sessionManager ?? AVFoundationCameraSessionManager()
        self.permissionStatus = authorizer.authorizationStatus()
        super.init()
    }

    /// Compatibility initializer for the existing barcode entry view.
    /// The shared scanner uses the default initializer and toggles metadata recognition in-place.
    convenience init(onBarcode: @escaping @MainActor (String) -> Bool) {
        self.init()
        barcodeDetectionEnabled = true
        barcodeDetectionHandler = { [weak self] value in
            guard let self, self.isSessionRunning else { return }
            if onBarcode(value) { self.stopSession() }
        }
    }

    /// Refreshes authorization status (e.g., after returning from iOS Settings) and updates session state.
    public func refreshPermissionStatus(startPreviewIfAuthorized: Bool = true) {
        let updated = authorizer.authorizationStatus()
        permissionStatus = updated
        if updated == .authorized && startPreviewIfAuthorized {
            guard sessionState != .starting && sessionState != .running else { return }
            _ = beginStartupTask()
        } else if updated != .authorized {
            stopSession()
        }
    }

    /// Prompts the user for camera permission when `.notDetermined`, or awaits session startup if authorized.
    @discardableResult
    public func requestPermissionAndStartIfNeeded() async -> CameraPermissionStatus {
        let current = authorizer.authorizationStatus()
        permissionStatus = current

        switch current {
        case .notDetermined:
            let granted = await authorizer.requestAccess()
            let resolved: CameraPermissionStatus = granted ? .authorized : authorizer.authorizationStatus()
            permissionStatus = resolved == .notDetermined ? (granted ? .authorized : .denied) : resolved
            if permissionStatus == .authorized {
                await startSession()
            } else {
                stopSession()
            }
            return permissionStatus
        case .authorized:
            await startSession()
            return .authorized
        case .denied, .restricted:
            stopSession()
            return current
        }
    }

    /// Configures (once) and starts the capture session if camera access is authorized.
    public func startSession() async {
        let status = authorizer.authorizationStatus()
        permissionStatus = status
        guard status == .authorized else {
            stopSession()
            return
        }

        if sessionState == .running {
            return
        }

        if let existingTask = activeStartTask {
            await existingTask.value
            return
        }

        let task = beginStartupTask()
        await task.value
    }

    private func beginStartupTask() -> Task<Void, Never> {
        startupGeneration &+= 1
        let generation = startupGeneration
        sessionState = .starting
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.performSessionStartup(generation: generation)
        }
        activeStartTask = task
        return task
    }

    private func performSessionStartup(generation: UInt64) async {
        defer {
            if startupGeneration == generation {
                activeStartTask = nil
            }
        }

        let outcome = await sessionManager.startSession()
        guard startupGeneration == generation, !Task.isCancelled else {
            return
        }

        guard authorizer.authorizationStatus() == .authorized else {
            isSessionRunning = false
            sessionState = .idle
            return
        }

        switch outcome {
        case .running(let torchAvailable):
            isCameraHardwareAvailable = true
            hasTorch = torchAvailable
            isSessionRunning = true
            sessionState = .running
            supportsBarcodeDetection = await sessionManager.setBarcodeDetection(
                enabled: barcodeDetectionEnabled,
                handler: barcodeDetectionHandler
            )
        case .unavailable:
            isCameraHardwareAvailable = false
            hasTorch = false
            isTorchOn = false
            isSessionRunning = false
            supportsBarcodeDetection = false
            sessionState = .unavailable
        }
    }

    /// Stops the capture session and turns off the torch.
    public func stopSession() {
        startupGeneration &+= 1
        activeStartTask?.cancel()
        activeStartTask = nil
        isTorchOn = false
        isSessionRunning = false
        if sessionState != .unavailable {
            sessionState = .idle
        }
        sessionManager.stopSession()
    }

    /// Enables or disables the camera torch when supported by the active device.
    public func setTorch(enabled: Bool) {
        Task { [weak self] in
            guard let self else { return }
            let applied = await sessionManager.setTorch(enabled: enabled)
            self.isTorchOn = applied
        }
    }

    /// Switches barcode recognition on the existing preview session without replacing its camera input.
    @discardableResult
    public func setBarcodeDetectionEnabled(
        _ enabled: Bool,
        onBarcode: BarcodeDetectionHandler? = nil
    ) async -> Bool {
        barcodeDetectionEnabled = enabled
        barcodeDetectionHandler = enabled ? onBarcode : nil
        let supported = await sessionManager.setBarcodeDetection(
            enabled: enabled,
            handler: enabled ? onBarcode : nil
        )
        supportsBarcodeDetection = supported
        return supported
    }

    /// Captures a single still image of the ingredient label.
    public func capturePhoto() async throws -> Data {
        let current = authorizer.authorizationStatus()
        permissionStatus = current
        switch current {
        case .denied:
            throw LabelScanError.cameraPermissionDenied
        case .restricted:
            throw LabelScanError.cameraPermissionRestricted
        case .notDetermined:
            throw LabelScanError.cameraPermissionDenied
        case .authorized:
            break
        }

        if sessionState == .starting {
            throw LabelScanError.captureFailed("Camera is still starting. Hold steady and try again.")
        }
        guard sessionState == .running, isCameraHardwareAvailable else {
            throw LabelScanError.cameraUnavailable
        }
        guard !isCapturingPhoto else {
            throw LabelScanError.captureFailed("A capture is already in progress.")
        }

        isCapturingPhoto = true
        defer { isCapturingPhoto = false }
        return try await sessionManager.capturePhoto(torchActive: isTorchOn)
    }
}

// MARK: - AVFoundation Session Manager

public final class AVFoundationCameraSessionManager: NSObject, CameraSessionManaging, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    public let previewSession = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "com.aesthelity.camera.session")
    private let photoOutput = AVCapturePhotoOutput()
    private let metadataOutput = AVCaptureMetadataOutput()
    private var videoDevice: AVCaptureDevice?
    private var isSessionConfigured = false
    private var hasBarcodeMetadataOutput = false
    private var activePhotoDelegate: PhotoCaptureDelegate?
    @MainActor private var onBarcode: BarcodeDetectionHandler?

    public override init() {
        super.init()
    }

    public func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let barcode = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              barcode.type == .ean13,
              let value = barcode.stringValue else { return }

        // The metadata output delegate is registered on the main queue.
        MainActor.assumeIsolated { onBarcode?(value) }
    }

    public func startSession() async -> CameraSessionStartupOutcome {
        await withCheckedContinuation { continuation in
            sessionQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: .unavailable)
                    return
                }
                let config = self.configureSessionIfNeeded()
                guard config.hardwareAvailable else {
                    continuation.resume(returning: .unavailable)
                    return
                }

                if !self.previewSession.isRunning {
                    self.previewSession.startRunning()
                }

                let outcome: CameraSessionStartupOutcome = self.previewSession.isRunning
                    ? .running(hasTorch: config.hasTorch)
                    : .unavailable
                continuation.resume(returning: outcome)
            }
        }
    }

    public func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if let device = self.videoDevice, device.hasTorch, device.torchMode != .off {
                try? device.lockForConfiguration()
                device.torchMode = .off
                device.unlockForConfiguration()
            }
            if self.previewSession.isRunning {
                self.previewSession.stopRunning()
            }
        }
    }

    public func setTorch(enabled: Bool) async -> Bool {
        await withCheckedContinuation { continuation in
            sessionQueue.async { [weak self] in
                guard let self, let device = self.videoDevice, device.hasTorch else {
                    continuation.resume(returning: false)
                    return
                }
                let targetMode: AVCaptureDevice.TorchMode = enabled ? .on : .off
                guard device.isTorchModeSupported(targetMode) else {
                    continuation.resume(returning: false)
                    return
                }
                do {
                    try device.lockForConfiguration()
                    device.torchMode = targetMode
                    device.unlockForConfiguration()
                    continuation.resume(returning: enabled)
                } catch {
                    continuation.resume(returning: false)
                }
            }
        }
    }

    @MainActor
    public func setBarcodeDetection(enabled: Bool, handler: BarcodeDetectionHandler?) async -> Bool {
        onBarcode = enabled ? handler : nil
        return await withCheckedContinuation { continuation in
            sessionQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: false)
                    return
                }
                guard hasBarcodeMetadataOutput else {
                    continuation.resume(returning: false)
                    return
                }
                metadataOutput.metadataObjectTypes = enabled ? [.ean13] : []
                continuation.resume(returning: true)
            }
        }
    }

    public func capturePhoto(torchActive: Bool) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: LabelScanError.captureFailed("Camera session was released."))
                    return
                }
                guard self.previewSession.isRunning else {
                    continuation.resume(throwing: LabelScanError.cameraUnavailable)
                    return
                }

                let settings = AVCapturePhotoSettings()
                if !torchActive, self.photoOutput.supportedFlashModes.contains(.auto) {
                    settings.flashMode = .auto
                } else if self.photoOutput.supportedFlashModes.contains(.off) {
                    settings.flashMode = .off
                }

                let delegate = PhotoCaptureDelegate { [weak self] result in
                    self?.activePhotoDelegate = nil
                    switch result {
                    case .success(let data):
                        continuation.resume(returning: data)
                    case .failure(let error):
                        continuation.resume(throwing: error)
                    }
                }
                self.activePhotoDelegate = delegate
                self.photoOutput.capturePhoto(with: settings, delegate: delegate)
            }
        }
    }

    private struct ConfigurationOutcome {
        let hardwareAvailable: Bool
        let hasTorch: Bool
    }

    private func configureSessionIfNeeded() -> ConfigurationOutcome {
        if isSessionConfigured, let existingDevice = videoDevice {
            return ConfigurationOutcome(hardwareAvailable: true, hasTorch: existingDevice.hasTorch)
        }

        let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
            ?? AVCaptureDevice.default(for: .video)
        guard let camera = device else {
            return ConfigurationOutcome(hardwareAvailable: false, hasTorch: false)
        }

        previewSession.beginConfiguration()
        defer { previewSession.commitConfiguration() }

        if previewSession.canSetSessionPreset(.photo) {
            previewSession.sessionPreset = .photo
        }

        do {
            let input = try AVCaptureDeviceInput(device: camera)
            if previewSession.canAddInput(input) {
                previewSession.addInput(input)
            } else {
                return ConfigurationOutcome(hardwareAvailable: false, hasTorch: false)
            }
        } catch {
            return ConfigurationOutcome(hardwareAvailable: false, hasTorch: false)
        }

        if previewSession.canAddOutput(photoOutput) {
            previewSession.addOutput(photoOutput)
        } else {
            return ConfigurationOutcome(hardwareAvailable: false, hasTorch: false)
        }

        if previewSession.canAddOutput(metadataOutput) {
            previewSession.addOutput(metadataOutput)
            metadataOutput.setMetadataObjectsDelegate(self, queue: .main)
            if metadataOutput.availableMetadataObjectTypes.contains(.ean13) {
                metadataOutput.metadataObjectTypes = []
                hasBarcodeMetadataOutput = true
            } else {
                previewSession.removeOutput(metadataOutput)
            }
        }

        try? camera.lockForConfiguration()
        if camera.isFocusModeSupported(.continuousAutoFocus) {
            camera.focusMode = .continuousAutoFocus
        }
        if camera.isExposureModeSupported(.continuousAutoExposure) {
            camera.exposureMode = .continuousAutoExposure
        }
        camera.unlockForConfiguration()

        videoDevice = camera
        isSessionConfigured = true
        return ConfigurationOutcome(hardwareAvailable: true, hasTorch: camera.hasTorch)
    }
}

// MARK: - AVCapturePhotoCaptureDelegate Bridge

private final class PhotoCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var completion: ((Result<Data, Error>) -> Void)?

    init(completion: @escaping (Result<Data, Error>) -> Void) {
        self.completion = completion
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        if let error {
            finish(with: .failure(LabelScanError.captureFailed(error.localizedDescription)))
            return
        }
        guard let data = photo.fileDataRepresentation(), !data.isEmpty else {
            finish(with: .failure(LabelScanError.unreadableImage))
            return
        }
        finish(with: .success(data))
    }

    private func finish(with result: Result<Data, Error>) {
        lock.lock()
        let callback = completion
        completion = nil
        lock.unlock()
        callback?(result)
    }
}

// MARK: - SwiftUI Camera Preview

public struct CameraPreviewView: UIViewRepresentable {
    public let session: AVCaptureSession

    public init(session: AVCaptureSession) {
        self.session = session
    }

    public func makeUIView(context: Context) -> PreviewLayerContainerView {
        let view = PreviewLayerContainerView()
        view.videoPreviewLayer.videoGravity = .resizeAspectFill
        view.videoPreviewLayer.session = session
        return view
    }

    public func updateUIView(_ uiView: PreviewLayerContainerView, context: Context) {
        if uiView.videoPreviewLayer.session !== session {
            uiView.videoPreviewLayer.session = session
        }
    }
}

public final class PreviewLayerContainerView: UIView {
    public override class var layerClass: AnyClass {
        AVCaptureVideoPreviewLayer.self
    }

    var videoPreviewLayer: AVCaptureVideoPreviewLayer {
        // Safe cast because `layerClass` returns `AVCaptureVideoPreviewLayer.self`.
        layer as! AVCaptureVideoPreviewLayer
    }
}
