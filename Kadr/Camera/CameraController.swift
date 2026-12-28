import AVFoundation
import CoreGraphics
import Foundation

enum CameraError: LocalizedError {
    case noCamera
    case cannotConfigure
    case noPhotoData

    var errorDescription: String? {
        switch self {
        case .noCamera: return "This device has no rear camera."
        case .cannotConfigure: return "The camera could not be started."
        case .noPhotoData: return "The camera did not return a photo. Try again."
        }
    }
}

enum FlashChoice: String, CaseIterable, Sendable {
    case off, auto, on

    var mode: AVCaptureDevice.FlashMode {
        switch self {
        case .off: return .off
        case .auto: return .auto
        case .on: return .on
        }
    }

    var symbol: String {
        switch self {
        case .off: return "bolt.slash.fill"
        case .auto: return "bolt.badge.automatic.fill"
        case .on: return "bolt.fill"
        }
    }

    var next: FlashChoice {
        switch self {
        case .off: return .auto
        case .auto: return .on
        case .on: return .off
        }
    }
}

/// What the camera on this phone can actually do. Read from the hardware, never assumed.
struct CameraFacts: Sendable, Equatable {
    var hasUltraWide = false
    var hasFlash = false
    var minimumZoom = 1.0
    var maximumZoom = 2.0
    var minimumBias = -2.0
    var maximumBias = 2.0
}

/// Owns the capture session. All session work happens on one private queue.
final class CameraController: NSObject {
    let session = AVCaptureSession()

    /// Called on the analysis queue for each frame chosen for analysis.
    var onFrame: ((CVPixelBuffer, CameraState) -> Void)?
    /// Called on the main queue with nil when the camera is running normally.
    var onProblem: ((String?) -> Void)?
    /// Called on the main queue when the scene changes after a manual focus.
    var onSceneChange: (() -> Void)?

    private let queue = DispatchQueue(label: "kadr.session", qos: .userInitiated)
    private let analysisQueue = DispatchQueue(label: "kadr.analysis", qos: .userInitiated)
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private var device: AVCaptureDevice?
    private var isConfigured = false
    private var pending: [Int64: PhotoDelegate] = [:]
    /// The device zoom factor that corresponds to the 1x lens.
    private var factorAtOneX = 1.0
    private var lastAnalysis: TimeInterval = 0
    private let analysisEnabled = Locked(true)

    // MARK: Setup

    /// Configures once and starts. The completion runs on the main queue.
    func start(completion: @escaping (Result<(AVCaptureDevice, CameraFacts), Error>) -> Void) {
        queue.async { [self] in
            do {
                if !isConfigured {
                    try configure()
                    finishConfiguration()
                    observe()
                    isConfigured = true
                }
                if !session.isRunning { session.startRunning() }
                guard let device else { throw CameraError.noCamera }
                let facts = self.facts(of: device)
                DispatchQueue.main.async { completion(.success((device, facts))) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    func stop() {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }

    private func configure() throws {
        // The dual wide camera is one virtual device that joins the 0.5x and 1x lenses,
        // so moving between them never interrupts the preview.
        guard let device = AVCaptureDevice.default(.builtInDualWideCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        else { throw CameraError.noCamera }
        let input = try AVCaptureDeviceInput(device: device)

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        guard session.canAddInput(input) else { throw CameraError.cannotConfigure }
        session.addInput(input)
        guard session.canAddOutput(photoOutput) else { throw CameraError.cannotConfigure }
        session.addOutput(photoOutput)

        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: analysisQueue)
        guard session.canAddOutput(videoOutput) else { throw CameraError.cannotConfigure }
        session.addOutput(videoOutput)
        self.device = device
    }

    /// Settings that depend on the format the session picked.
    private func finishConfiguration() {
        guard let device else { return }
        photoOutput.maxPhotoQualityPrioritization = .quality
        let largest = device.activeFormat.supportedMaxPhotoDimensions.max {
            Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height)
        }
        if let largest { photoOutput.maxPhotoDimensions = largest }

        factorAtOneX = device.virtualDeviceSwitchOverVideoZoomFactors.first?.doubleValue ?? 1
        change { device in
            device.videoZoomFactor = CGFloat(self.factorAtOneX)
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
            if device.isLowLightBoostSupported { device.automaticallyEnablesLowLightBoostWhenAvailable = true }
        }
    }

    private func facts(of device: AVCaptureDevice) -> CameraFacts {
        let hasUltraWide = device.constituentDevices.contains { $0.deviceType == .builtInUltraWideCamera }
        return CameraFacts(
            hasUltraWide: hasUltraWide,
            hasFlash: device.hasFlash,
            minimumZoom: Double(device.minAvailableVideoZoomFactor) / factorAtOneX,
            // Past 2x an iPhone 11 is only enlarging pixels, so the app stops there.
            maximumZoom: min(Double(device.maxAvailableVideoZoomFactor) / factorAtOneX, 2),
            minimumBias: Double(device.minExposureTargetBias),
            maximumBias: Double(device.maxExposureTargetBias)
        )
    }

    private func observe() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(interrupted(_:)),
                           name: AVCaptureSession.wasInterruptedNotification, object: session)
        center.addObserver(self, selector: #selector(resumed(_:)),
                           name: AVCaptureSession.interruptionEndedNotification, object: session)
        center.addObserver(self, selector: #selector(failed(_:)),
                           name: AVCaptureSession.runtimeErrorNotification, object: session)
        center.addObserver(self, selector: #selector(sceneChanged(_:)),
                           name: AVCaptureDevice.subjectAreaDidChangeNotification, object: device)
    }

    @objc private func interrupted(_ note: Notification) {
        let raw = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
        let message: String
        switch raw.flatMap(AVCaptureSession.InterruptionReason.init(rawValue:)) {
        case .videoDeviceInUseByAnotherClient: message = "Another app is using the camera"
        case .videoDeviceNotAvailableDueToSystemPressure: message = "The phone is too hot. Let it cool down"
        default: message = "Camera paused"
        }
        DispatchQueue.main.async { self.onProblem?(message) }
    }

    @objc private func resumed(_ note: Notification) {
        DispatchQueue.main.async { self.onProblem?(nil) }
    }

    @objc private func failed(_ note: Notification) {
        queue.async { [self] in
            session.startRunning()
            let message = session.isRunning ? nil : "The camera stopped. Close and reopen the app"
            DispatchQueue.main.async { self.onProblem?(message) }
        }
    }

    @objc private func sceneChanged(_ note: Notification) {
        queue.async { [self] in
            change { device in
                Self.focus(device, at: CGPoint(x: 0.5, y: 0.5), locked: false)
            }
            DispatchQueue.main.async { self.onSceneChange?() }
        }
    }

    // MARK: Controls

    func setAnalysis(enabled: Bool) { analysisEnabled.value = enabled }

    /// Zoom in the units shown on screen: 0.5 is the ultra-wide lens and 1 is the main lens.
    func setZoom(_ zoom: Double, animated: Bool) {
        queue.async { [self] in
            change { device in
                let factor = CGFloat(zoom * self.factorAtOneX)
                    .clamped(device.minAvailableVideoZoomFactor, device.maxAvailableVideoZoomFactor)
                if animated {
                    device.ramp(toVideoZoomFactor: factor, withRate: 8)
                } else {
                    device.cancelVideoZoomRamp()
                    device.videoZoomFactor = factor
                }
            }
        }
    }

    func setBias(_ bias: Double) {
        queue.async { [self] in
            change { device in
                let value = Float(bias).clamped(device.minExposureTargetBias, device.maxExposureTargetBias)
                device.setExposureTargetBias(value, completionHandler: nil)
            }
        }
    }

    /// Aims focus at a point in the sensor's frame. `manual` also meters there and then holds focus.
    /// The completion reports, on the main queue, whether the lens in use can focus at all.
    func focus(at point: CGPoint, manual: Bool, completion: ((Bool) -> Void)? = nil) {
        queue.async { [self] in
            var canFocus = false
            change { device in
                // On an iPhone 11 the 0.5x lens has fixed focus. Ask the lens in use, not the pair.
                let lens = device.activePrimaryConstituent ?? device
                canFocus = lens.isFocusPointOfInterestSupported && device.isFocusPointOfInterestSupported
                if canFocus { Self.focus(device, at: point, locked: manual) }
                if manual, device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = point
                    device.exposureMode = .continuousAutoExposure
                }
                device.isSubjectAreaChangeMonitoringEnabled = manual
            }
            if let completion { DispatchQueue.main.async { completion(canFocus) } }
        }
    }

    private static func focus(_ device: AVCaptureDevice, at point: CGPoint, locked: Bool) {
        let mode: AVCaptureDevice.FocusMode = locked ? .autoFocus : .continuousAutoFocus
        if device.isFocusPointOfInterestSupported, device.isFocusModeSupported(mode) {
            device.focusPointOfInterest = point
            device.focusMode = mode
        }
        if !locked, device.isExposurePointOfInterestSupported,
           device.isExposureModeSupported(.continuousAutoExposure) {
            // Setting this again without need would make the picture pulse.
            let center = CGPoint(x: 0.5, y: 0.5)
            if device.exposurePointOfInterest != center {
                device.exposurePointOfInterest = center
                device.exposureMode = .continuousAutoExposure
            }
        }
    }

    private func change(_ body: (AVCaptureDevice) -> Void) {
        guard let device, (try? device.lockForConfiguration()) != nil else { return }
        body(device)
        device.unlockForConfiguration()
    }

    // MARK: Capture

    /// Takes one full-quality photo. `onExposure` and `completion` run on the main queue.
    func capture(
        captureAngle: CGFloat, flash: FlashChoice, subjectIsMoving: Bool,
        onExposure: @escaping () -> Void,
        completion: @escaping (Result<Data, Error>) -> Void
    ) {
        queue.async { [self] in
            guard session.isRunning, let device else {
                DispatchQueue.main.async { completion(.failure(CameraError.cannotConfigure)) }
                return
            }
            let settings: AVCapturePhotoSettings
            if photoOutput.availablePhotoCodecTypes.contains(.hevc) {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
            } else {
                settings = AVCapturePhotoSettings()
            }
            settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
            // Highest quality merges several exposures, which smears anything that moves.
            settings.photoQualityPrioritization = subjectIsMoving ? .balanced : .quality
            if device.hasFlash, photoOutput.supportedFlashModes.contains(flash.mode) {
                settings.flashMode = flash.mode
            }
            if let connection = photoOutput.connection(with: .video),
               connection.isVideoRotationAngleSupported(captureAngle) {
                connection.videoRotationAngle = captureAngle
            }

            let id = settings.uniqueID
            let delegate = PhotoDelegate(
                onExposure: { DispatchQueue.main.async(execute: onExposure) },
                completion: { [weak self] result in
                    self?.queue.async { self?.pending[id] = nil }
                    DispatchQueue.main.async { completion(result) }
                }
            )
            pending[id] = delegate
            photoOutput.capturePhoto(with: settings, delegate: delegate)
        }
    }

    // MARK: Live state

    private func state(of device: AVCaptureDevice) -> CameraState {
        let seconds = CMTimeGetSeconds(device.exposureDuration)
        let iso = Double(device.iso)
        let aperture = Double(device.lensAperture)
        var ev100: Double?
        if seconds > 0, iso > 0, aperture > 0 {
            // Exposure value at ISO 100, corrected for compensation, describes the light itself.
            ev100 = log2(aperture * aperture / seconds * 100 / iso) + Double(device.exposureTargetBias)
        }
        return CameraState(
            zoom: Double(device.videoZoomFactor) / factorAtOneX,
            bias: Double(device.exposureTargetBias),
            ev100: ev100,
            iso: iso,
            ultraWideAvailable: Double(device.minAvailableVideoZoomFactor) / factorAtOneX < 0.95,
            isAdjustingExposure: device.isAdjustingExposure
        )
    }

    /// Analyzes less often when the phone runs warm, so the preview stays smooth.
    private var analysisInterval: TimeInterval {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal, .fair: return 0.16
        case .serious: return 0.4
        case .critical: return 1.0
        @unknown default: return 0.4
        }
    }
}

extension CameraController: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        guard analysisEnabled.value, now - lastAnalysis >= analysisInterval,
              let device, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer)
        else { return }
        lastAnalysis = now
        onFrame?(buffer, state(of: device))
    }
}

/// Collects one capture. The controller keeps it alive until the photo is complete.
private final class PhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate {
    private let onExposure: () -> Void
    private let completion: (Result<Data, Error>) -> Void
    private var data: Data?
    private var processingError: Error?

    init(onExposure: @escaping () -> Void, completion: @escaping (Result<Data, Error>) -> Void) {
        self.onExposure = onExposure
        self.completion = completion
    }

    func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor settings: AVCaptureResolvedPhotoSettings) {
        onExposure()
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error {
            processingError = error
        } else {
            data = photo.fileDataRepresentation()
        }
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput, didFinishCaptureFor settings: AVCaptureResolvedPhotoSettings, error: Error?
    ) {
        if let error = error ?? processingError {
            completion(.failure(error))
        } else if let data {
            completion(.success(data))
        } else {
            completion(.failure(CameraError.noPhotoData))
        }
    }
}
