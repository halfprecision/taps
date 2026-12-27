#if os(iOS)
@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Observation
import TapsCore
import UniformTypeIdentifiers

enum CameraPosition: Equatable, Sendable {
    case back
    case front

    var avPosition: AVCaptureDevice.Position {
        switch self {
        case .back:
            return .back
        case .front:
            return .front
        }
    }

    var flipped: CameraPosition {
        self == .back ? .front : .back
    }
}

enum CameraFlash: Equatable, Sendable {
    case off
    case automatic
    case on

    var next: CameraFlash {
        switch self {
        case .off:
            return .automatic
        case .automatic:
            return .on
        case .on:
            return .off
        }
    }

    var symbolName: String {
        switch self {
        case .off:
            return "bolt.slash.fill"
        case .automatic:
            return "bolt.badge.automatic.fill"
        case .on:
            return "bolt.fill"
        }
    }

    var label: String {
        switch self {
        case .off:
            return "Flash off"
        case .automatic:
            return "Flash automatic"
        case .on:
            return "Flash on"
        }
    }

    var avMode: AVCaptureDevice.FlashMode {
        switch self {
        case .off:
            return .off
        case .automatic:
            return .auto
        case .on:
            return .on
        }
    }
}

enum CameraSessionResult: Equatable, Sendable {
    case started(hasFlash: Bool)
    case unavailable
    case failed
    case stopped
}

enum CameraSessionError: Error, Equatable, Sendable {
    case stopped
    case notRunning
    case busy
    case captureFailed
    case processingFailed
}

final class CameraSession: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    let session = AVCaptureSession()

    private let photoOutput = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "taps.camera.session")
    private let stateLock = NSLock()
    private var generation = 0
    private var currentInput: AVCaptureDeviceInput?
    private var currentDevice: AVCaptureDevice?
    private var configured = false
    private var isRunning = false
    private var pendingCapture: PendingCapture?

    private struct PendingCapture {
        let id: UUID
        let continuation: CheckedContinuation<Data, any Error>
    }

    private enum ConfigureResult {
        case configured(hasFlash: Bool)
        case unavailable
        case failed
    }

    static func videoDevice(for position: CameraPosition) -> AVCaptureDevice? {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera],
            mediaType: .video,
            position: position.avPosition
        )
        return discovery.devices.first
    }

    private func bumpGeneration() -> Int {
        stateLock.lock()
        defer {
            stateLock.unlock()
        }
        generation += 1
        return generation
    }

    private func currentGeneration() -> Int {
        stateLock.lock()
        defer {
            stateLock.unlock()
        }
        return generation
    }

    private func isCurrent(_ value: Int) -> Bool {
        stateLock.lock()
        defer {
            stateLock.unlock()
        }
        return generation == value
    }

    func start(position: CameraPosition) async -> CameraSessionResult {
        let token = bumpGeneration()
        return await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: .stopped)
                    return
                }
                guard self.isCurrent(token) else {
                    continuation.resume(returning: .stopped)
                    return
                }
                switch self.configureOnQueue(position: position) {
                case .unavailable:
                    continuation.resume(returning: .unavailable)
                    return
                case .failed:
                    continuation.resume(returning: .failed)
                    return
                case .configured(let hasFlash):
                    if !self.isCurrent(token) {
                        self.stopSessionOnQueue()
                        continuation.resume(returning: .stopped)
                        return
                    }
                    if !self.session.isRunning {
                        self.session.startRunning()
                    }
                    if !self.isCurrent(token) {
                        self.stopSessionOnQueue()
                        continuation.resume(returning: .stopped)
                        return
                    }
                    self.isRunning = true
                    continuation.resume(returning: .started(hasFlash: hasFlash))
                }
            }
        }
    }

    func switchPosition(to position: CameraPosition) async -> CameraSessionResult {
        let token = currentGeneration()
        return await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: .stopped)
                    return
                }
                guard self.isCurrent(token), self.isRunning else {
                    continuation.resume(returning: .stopped)
                    return
                }
                switch self.configureOnQueue(position: position) {
                case .unavailable:
                    continuation.resume(returning: .unavailable)
                case .failed:
                    continuation.resume(returning: .failed)
                case .configured(let hasFlash):
                    if !self.isCurrent(token) {
                        self.stopSessionOnQueue()
                        continuation.resume(returning: .stopped)
                        return
                    }
                    continuation.resume(returning: .started(hasFlash: hasFlash))
                }
            }
        }
    }

    func stop() {
        _ = bumpGeneration()
        queue.async { [weak self] in
            self?.stopSessionOnQueue()
        }
    }

    func capture(flash: CameraFlash, rotationAngle: CGFloat) async throws -> Data {
        let token = currentGeneration()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: CameraSessionError.stopped)
                    return
                }
                guard self.isCurrent(token), self.isRunning, self.currentInput != nil else {
                    continuation.resume(throwing: CameraSessionError.notRunning)
                    return
                }
                guard self.pendingCapture == nil else {
                    continuation.resume(throwing: CameraSessionError.busy)
                    return
                }
                if let connection = self.photoOutput.connection(with: .video),
                   connection.isVideoRotationAngleSupported(rotationAngle) {
                    connection.videoRotationAngle = rotationAngle
                }
                let settings = AVCapturePhotoSettings()
                if let device = self.currentDevice,
                   device.hasFlash,
                   device.isFlashModeSupported(flash.avMode) {
                    settings.flashMode = flash.avMode
                }
                settings.photoQualityPrioritization = .quality
                self.pendingCapture = PendingCapture(
                    id: UUID(),
                    continuation: continuation
                )
                self.photoOutput.capturePhoto(with: settings, delegate: self)
            }
        }
    }

    private func configureOnQueue(position: CameraPosition) -> ConfigureResult {
        guard let device = Self.videoDevice(for: position) else {
            return .unavailable
        }
        let previousInput = currentInput
        let previousDevice = currentDevice
        session.beginConfiguration()
        if !configured {
            session.sessionPreset = .photo
            guard session.canAddOutput(photoOutput) else {
                session.commitConfiguration()
                return .failed
            }
            session.addOutput(photoOutput)
            configured = true
        }
        if let previousInput {
            session.removeInput(previousInput)
            currentInput = nil
        }
        guard let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            if let previousInput, session.canAddInput(previousInput) {
                session.addInput(previousInput)
                currentInput = previousInput
                currentDevice = previousDevice
            }
            session.commitConfiguration()
            return .failed
        }
        session.addInput(input)
        currentInput = input
        currentDevice = device
        session.commitConfiguration()
        return .configured(hasFlash: device.hasFlash)
    }

    private func stopSessionOnQueue() {
        if let pending = pendingCapture {
            pendingCapture = nil
            pending.continuation.resume(throwing: CameraSessionError.stopped)
        }
        if session.isRunning {
            session.stopRunning()
        }
        isRunning = false
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: (any Error)?
    ) {
        let data = error == nil ? photo.fileDataRepresentation() : nil
        let failed = error != nil || data == nil
        queue.async { [weak self] in
            self?.completeCapture(data: data, failed: failed)
        }
    }

    private func completeCapture(data: Data?, failed: Bool) {
        guard let pending = pendingCapture else {
            return
        }
        pendingCapture = nil
        if failed {
            pending.continuation.resume(throwing: CameraSessionError.captureFailed)
            return
        }
        guard let data else {
            pending.continuation.resume(throwing: CameraSessionError.captureFailed)
            return
        }
        pending.continuation.resume(returning: data)
    }
}

enum CameraImageProcessor {
    static func jpeg(from data: Data, format: CameraFormat, mirror: Bool) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw CameraSessionError.processingFailed
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let rawWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let rawHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        let maxPixel = max(rawWidth, rawHeight)
        guard maxPixel > 0 else {
            throw CameraSessionError.processingFailed
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let oriented = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            options as CFDictionary
        ) else {
            throw CameraSessionError.processingFailed
        }
        let imageRect = CGRect(x: 0, y: 0, width: oriented.width, height: oriented.height)
        let crop = format.cropRect(
            width: CGFloat(oriented.width),
            height: CGFloat(oriented.height)
        )
        .integral
        .intersection(imageRect)
        guard !crop.isNull, crop.width >= 1, crop.height >= 1,
              let cropped = oriented.cropping(to: crop) else {
            throw CameraSessionError.processingFailed
        }
        let finalImage: CGImage
        if mirror {
            guard let mirrored = mirrorImage(cropped) else {
                throw CameraSessionError.processingFailed
            }
            finalImage = mirrored
        } else {
            finalImage = cropped
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw CameraSessionError.processingFailed
        }
        let destinationOptions: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.9,
        ]
        CGImageDestinationAddImage(destination, finalImage, destinationOptions as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw CameraSessionError.processingFailed
        }
        return output as Data
    }

    private static func mirrorImage(_ image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0,
              let context = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        context.translateBy(x: CGFloat(width), y: 0)
        context.scaleBy(x: -1, y: 1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

@MainActor
@Observable
final class CameraModel {
    enum State: Equatable, Sendable {
        case idle
        case starting
        case running
        case denied
        case unavailable
        case failed
    }

    private(set) var state: State = .idle
    var flash: CameraFlash = .off
    var format: CameraFormat = .fourThree
    private(set) var isCapturing = false
    private(set) var hasFlash = false
    private(set) var position: CameraPosition = .back

    let session = CameraSession()
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored var previewLayer: AVCaptureVideoPreviewLayer?
    @ObservationIgnored private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?

    func attachPreviewLayer(_ layer: AVCaptureVideoPreviewLayer) {
        if previewLayer === layer {
            return
        }
        previewLayer = layer
        rebuildRotationCoordinator()
    }

    func start() {
        guard state != .starting && state != .running else {
            return
        }
        generation += 1
        let token = generation
        state = .starting
        startTask?.cancel()
        startTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            guard CameraSession.videoDevice(for: self.position) != nil else {
                if self.generation == token {
                    self.state = .unavailable
                }
                return
            }
            let status = AVCaptureDevice.authorizationStatus(for: .video)
            let allowed: Bool
            switch status {
            case .authorized:
                allowed = true
            case .notDetermined:
                allowed = await withCheckedContinuation { continuation in
                    AVCaptureDevice.requestAccess(for: .video) { granted in
                        continuation.resume(returning: granted)
                    }
                }
            case .denied, .restricted:
                allowed = false
            @unknown default:
                allowed = false
            }
            guard !Task.isCancelled, self.generation == token else {
                return
            }
            guard allowed else {
                self.state = .denied
                return
            }
            let result = await self.session.start(position: self.position)
            guard !Task.isCancelled, self.generation == token else {
                self.session.stop()
                return
            }
            switch result {
            case .started(let hasFlash):
                self.hasFlash = hasFlash
                self.state = .running
                self.rebuildRotationCoordinator()
            case .unavailable:
                self.state = .unavailable
            case .failed:
                self.state = .failed
            case .stopped:
                break
            }
        }
    }

    func stop() {
        generation += 1
        startTask?.cancel()
        startTask = nil
        session.stop()
        state = .idle
        hasFlash = false
        isCapturing = false
    }

    func cycleFlash() {
        flash = flash.next
    }

    func cycleFormat() {
        format = format.next
    }

    func flipCamera() {
        guard state == .running, !isCapturing else {
            return
        }
        let next = position.flipped
        let token = generation
        Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            let result = await self.session.switchPosition(to: next)
            guard self.generation == token else {
                return
            }
            switch result {
            case .started(let hasFlash):
                self.position = next
                self.hasFlash = hasFlash
                self.rebuildRotationCoordinator()
            case .unavailable, .failed, .stopped:
                break
            }
        }
    }

    func capture() async -> Result<AttachmentDraft, AttachmentProblem>? {
        guard state == .running, !isCapturing else {
            return nil
        }
        isCapturing = true
        let token = generation
        defer {
            if generation == token {
                isCapturing = false
            }
        }
        let flashMode = flash
        let cameraFormat = format
        let mirror = position == .front
        let angle = rotationCoordinator?.videoRotationAngleForHorizonLevelCapture
            ?? previewLayer?.connection?.videoRotationAngle
            ?? 90
        do {
            let raw = try await session.capture(flash: flashMode, rotationAngle: angle)
            guard generation == token else {
                return nil
            }
            let draft = try await Task.detached(priority: .userInitiated) {
                let processed = try CameraImageProcessor.jpeg(
                    from: raw,
                    format: cameraFormat,
                    mirror: mirror
                )
                return try AttachmentDraft.picture(data: processed)
            }.value
            guard generation == token else {
                return nil
            }
            return .success(draft)
        } catch let problem as AttachmentProblem {
            guard generation == token else {
                return nil
            }
            return .failure(problem)
        } catch is CameraSessionError {
            guard generation == token else {
                return nil
            }
            return .failure(.unreadable)
        } catch {
            guard generation == token else {
                return nil
            }
            return .failure(AttachmentProblem(error))
        }
    }

    private func rebuildRotationCoordinator() {
        guard let previewLayer,
              let device = CameraSession.videoDevice(for: position) else {
            rotationCoordinator = nil
            return
        }
        rotationCoordinator = AVCaptureDevice.RotationCoordinator(
            device: device,
            previewLayer: previewLayer
        )
    }
}
#endif
