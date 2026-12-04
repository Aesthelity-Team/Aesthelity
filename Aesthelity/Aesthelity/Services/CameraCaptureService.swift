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

/// Manages camera permissions, live `AVCaptureSession` preview, torch state, and photo capture.
@MainActor
public final class CameraCaptureController: NSObject, ObservableObject {
    @Published public private(set) var permissionStatus: CameraPermissionStatus
    @Published public private(set) var isSessionRunning: Bool = false
    @Published public private(set) var isCameraHardwareAvailable: Bool = false
    @Published public private(set) var isCapturingPhoto: Bool = false
    @Published public private(set) var hasTorch: Bool = false
    @Published public private(set) var isTorchOn: Bool = false

    public let previewSession = AVCaptureSession()

    private let authorizer: any CameraAuthorizing
    private let sessionQueue = DispatchQueue(label: "com.aesthelity.camera.session")
    private let photoOutput = AVCapturePhotoOutput()
    private let storage = SessionStorage()

    private var activePhotoDelegate: PhotoCaptureDelegate?

    public init(authorizer: any CameraAuthorizing = AVFoundationCameraAuthorizer()) {
        self.authorizer = authorizer
        self.permissionStatus = authorizer.authorizationStatus()
        super.init()
    }

    /// Refreshes authorization status (e.g., after returning from iOS Settings) and updates session state.
    public func refreshPermissionStatus(startPreviewIfAuthorized: Bool = true) {
        let updated = authorizer.authorizationStatus()
        permissionStatus = updated
        if updated == .authorized && startPreviewIfAuthorized {
            startSession()
        } else if updated != .authorized {
            stopSession()
        }
    }

    /// Prompts the user for camera permission when `.notDetermined`, or refreshes current status.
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
                startSession()
            }
            return permissionStatus
        case .authorized:
            startSession()
            return .authorized
        case .denied, .restricted:
            stopSession()
            return current
        }
    }

    /// Configures (once) and starts the capture session if camera access is authorized and hardware exists.
    public func startSession() {
        let status = authorizer.authorizationStatus()
        permissionStatus = status
        guard status == .authorized else {
            stopSession()
            return
        }

        let session = previewSession
        let output = photoOutput
        let storage = self.storage
        sessionQueue.async {
            let config = Self.configureSessionIfNeeded(session: session, photoOutput: output, storage: storage)
            guard config.hardwareAvailable else {
                Task { @MainActor [weak self] in
                    self?.isCameraHardwareAvailable = false
                    self?.isSessionRunning = false
                    self?.hasTorch = false
                    self?.isTorchOn = false
                }
                return
            }

            if !session.isRunning {
                session.startRunning()
            }

            let running = session.isRunning
            let torchAvailable = config.hasTorch
            Task { @MainActor [weak self] in
                self?.isCameraHardwareAvailable = true
                self?.hasTorch = torchAvailable
                self?.isSessionRunning = running
            }
        }
    }

    /// Stops the capture session and turns off the torch.
    public func stopSession() {
        let session = previewSession
        let storage = self.storage
        isTorchOn = false
        sessionQueue.async {
            if let device = storage.videoDevice, device.hasTorch, device.torchMode != .off {
                try? device.lockForConfiguration()
                device.torchMode = .off
                device.unlockForConfiguration()
            }
            if session.isRunning {
                session.stopRunning()
            }
            Task { @MainActor [weak self] in
                self?.isSessionRunning = false
            }
        }
    }

    /// Enables or disables the camera torch when supported by the active device.
    public func setTorch(enabled: Bool) {
        let storage = self.storage
        sessionQueue.async {
            guard let device = storage.videoDevice, device.hasTorch else {
                Task { @MainActor [weak self] in
                    self?.isTorchOn = false
                }
                return
            }
            let targetMode: AVCaptureDevice.TorchMode = enabled ? .on : .off
            guard device.isTorchModeSupported(targetMode) else {
                Task { @MainActor [weak self] in
                    self?.isTorchOn = false
                }
                return
            }
            do {
                try device.lockForConfiguration()
                device.torchMode = targetMode
                device.unlockForConfiguration()
                Task { @MainActor [weak self] in
                    self?.isTorchOn = enabled
                }
            } catch {
                Task { @MainActor [weak self] in
                    self?.isTorchOn = false
                }
            }
        }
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

        guard isCameraHardwareAvailable else {
            throw LabelScanError.cameraUnavailable
        }
        guard !isCapturingPhoto else {
            throw LabelScanError.captureFailed("A capture is already in progress.")
        }

        isCapturingPhoto = true
        defer { isCapturingPhoto = false }

        let session = previewSession
        let output = photoOutput
        let torchActive = isTorchOn

        return try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: LabelScanError.captureFailed("Camera controller was released."))
                    return
                }
                guard session.isRunning else {
                    continuation.resume(throwing: LabelScanError.cameraUnavailable)
                    return
                }

                let settings = AVCapturePhotoSettings()
                if !torchActive, output.supportedFlashModes.contains(.auto) {
                    settings.flashMode = .auto
                } else if output.supportedFlashModes.contains(.off) {
                    settings.flashMode = .off
                }

                let delegate = PhotoCaptureDelegate { [weak self] result in
                    Task { @MainActor [weak self] in
                        self?.activePhotoDelegate = nil
                        switch result {
                        case .success(let data):
                            continuation.resume(returning: data)
                        case .failure(let error):
                            continuation.resume(throwing: error)
                        }
                    }
                }
                Task { @MainActor [weak self] in
                    self?.activePhotoDelegate = delegate
                }
                output.capturePhoto(with: settings, delegate: delegate)
            }
        }
    }

    // MARK: - Session Configuration (Session Queue)

    private final class SessionStorage: @unchecked Sendable {
        var videoDevice: AVCaptureDevice?
        var isSessionConfigured = false
    }

    private struct ConfigurationOutcome {
        let hardwareAvailable: Bool
        let hasTorch: Bool
    }

    private nonisolated static func configureSessionIfNeeded(
        session: AVCaptureSession,
        photoOutput: AVCapturePhotoOutput,
        storage: SessionStorage
    ) -> ConfigurationOutcome {
        // Accessed exclusively on sessionQueue.
        if storage.isSessionConfigured, let existingDevice = storage.videoDevice {
            return ConfigurationOutcome(hardwareAvailable: true, hasTorch: existingDevice.hasTorch)
        }

        let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
            ?? AVCaptureDevice.default(for: .video)
        guard let camera = device else {
            return ConfigurationOutcome(hardwareAvailable: false, hasTorch: false)
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if session.canSetSessionPreset(.photo) {
            session.sessionPreset = .photo
        }

        do {
            let input = try AVCaptureDeviceInput(device: camera)
            if session.canAddInput(input) {
                session.addInput(input)
            } else {
                return ConfigurationOutcome(hardwareAvailable: false, hasTorch: false)
            }
        } catch {
            return ConfigurationOutcome(hardwareAvailable: false, hasTorch: false)
        }

        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
        } else {
            return ConfigurationOutcome(hardwareAvailable: false, hasTorch: false)
        }

        try? camera.lockForConfiguration()
        if camera.isFocusModeSupported(.continuousAutoFocus) {
            camera.focusMode = .continuousAutoFocus
        }
        if camera.isExposureModeSupported(.continuousAutoExposure) {
            camera.exposureMode = .continuousAutoExposure
        }
        camera.unlockForConfiguration()

        storage.videoDevice = camera
        storage.isSessionConfigured = true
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
