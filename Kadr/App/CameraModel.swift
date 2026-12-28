import AVFoundation
import Combine
import SwiftUI
import UIKit

/// Choices that survive a restart.
final class AppSettings: ObservableObject {
    @AppStorage("coach") var coachOn = true
    @AppStorage("grid") var showsGrid = true
    @AppStorage("autoExposure") var autoExposure = true
    @AppStorage("backgroundBlur") var backgroundBlur = true
    @AppStorage("readout") var showsReadout = false
}

/// The level line updates 20 times a second, so it lives apart from the rest of the screen's state.
@MainActor
final class LevelModel: ObservableObject {
    @Published var sample = MotionSample()
}

/// Connects the camera, the live coach, editing and saving to the screen.
@MainActor
final class CameraModel: ObservableObject {
    enum Access: Equatable {
        case checking, ready, denied
        case failed(String)
    }

    struct Reticle: Equatable {
        var id = UUID()
        /// Position in the preview, 0...1.
        var point: CGPoint
        var canFocus: Bool
    }

    @Published var access: Access = .checking
    @Published var problem: String?
    @Published var facts = CameraFacts()
    @Published var guidance = Guidance.none
    @Published var lensAdvice: LensAdvice?
    @Published var scene: SceneKind = .general
    @Published var orientation = FrameOrientation.portrait
    /// Where the camera is focusing by itself, in the preview.
    @Published var autoFocusPoint: CGPoint?
    @Published var reticle: Reticle?
    @Published var zoom = 1.0
    @Published var bias = 0.0
    @Published var biasIsManual = false
    @Published var flash: FlashChoice = .off
    @Published var isCapturing = false
    @Published var shutterBlink = false
    @Published var notice: String?
    @Published var readout = ""

    let settings: AppSettings
    let store: ShotStore
    let level = LevelModel()
    let camera = CameraController()

    private let motion = MotionReader()
    private let engine = EditEngine()
    private let liveOrientation = Locked(FrameOrientation.portrait)
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotationWatch: NSKeyValueObservation?
    private var captureAngle: CGFloat = 90
    private var subjectIsMoving = false
    private var holdsManualFocus = false
    private var zoomAtPinchStart: Double?
    private var ignoresMeasuredZoomUntil = Date.distantPast
    private var wantsToRun = false
    private var forwarding: AnyCancellable?
    private var noticeTask: Task<Void, Never>?
    private let readyFeedback = UIImpactFeedbackGenerator(style: .soft)

    init(settings: AppSettings, store: ShotStore) {
        self.settings = settings
        self.store = store
        forwarding = settings.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }

        camera.onFrame = Self.frameHandler(motion: motion.latest, orientation: liveOrientation) { [weak self] result in
            Task { @MainActor in self?.apply(result) }
        }
        camera.onProblem = { [weak self] message in
            Task { @MainActor in self?.problem = message }
        }
        camera.onSceneChange = { [weak self] in
            Task { @MainActor in self?.releaseManualFocus() }
        }
        motion.onSample = { [weak self] sample in
            Task { @MainActor in self?.level.sample = sample }
        }
    }

    /// Built outside the main actor because frames arrive on the analysis queue.
    private nonisolated static func frameHandler(
        motion: Locked<MotionSample>, orientation: Locked<FrameOrientation>,
        deliver: @escaping @Sendable (LiveResult) -> Void
    ) -> (CVPixelBuffer, CameraState) -> Void {
        let pipeline = LivePipeline()
        return { buffer, state in
            deliver(pipeline.process(buffer, camera: state, motion: motion.value, orientation: orientation.value))
        }
    }

    // MARK: Starting and stopping

    func start() async {
        wantsToRun = true
        var allowed = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            allowed = await AVCaptureDevice.requestAccess(for: .video)
        }
        guard allowed else {
            access = .denied
            return
        }
        guard wantsToRun else { return }
        motion.start()
        camera.setAnalysis(enabled: settings.coachOn || settings.autoExposure)
        camera.start { [weak self] result in
            Task { @MainActor in self?.cameraStarted(result) }
        }
    }

    func stop() {
        wantsToRun = false
        motion.stop()
        camera.stop()
        guidance = .none
        lensAdvice = nil
    }

    private func cameraStarted(_ result: Result<(AVCaptureDevice, CameraFacts), Error>) {
        switch result {
        case .success(let (device, facts)):
            self.facts = facts
            access = .ready
            problem = nil
            followRotation(of: device)
        case .failure(let error):
            access = .failed(error.localizedDescription)
        }
    }

    func attach(_ layer: AVCaptureVideoPreviewLayer) {
        previewLayer = layer
        if let connection = layer.connection, connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
    }

    /// The screen stays in portrait. Photos and guidance follow gravity instead.
    private func followRotation(of device: AVCaptureDevice) {
        if let connection = previewLayer?.connection, connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        guard rotation == nil else { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        rotation = coordinator
        rotationWatch = coordinator.observe(
            \.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]
        ) { [weak self] coordinator, _ in
            let angle = coordinator.videoRotationAngleForHorizonLevelCapture
            Task { @MainActor in self?.turned(to: angle) }
        }
    }

    private func turned(to angle: CGFloat) {
        captureAngle = angle
        let next = FrameOrientation(captureAngle: angle)
        liveOrientation.value = next
        if next != orientation {
            guidance = .none
            withAnimation(.snappy) { orientation = next }
        }
    }

    // MARK: Live results

    func apply(_ result: LiveResult) {
        // A result measured before the phone was turned describes the wrong frame.
        guard result.orientation == orientation, access == .ready else { return }
        subjectIsMoving = result.subjectIsMoving
        // Frames still in flight carry the old zoom right after the user changes it.
        if zoomAtPinchStart == nil, Date.now > ignoresMeasuredZoomUntil { zoom = result.zoom }

        if settings.coachOn {
            let wasReady = guidance.kind == .good
            if guidance != result.guidance {
                let changedKind = guidance.kind != result.guidance.kind
                withAnimation(changedKind ? .snappy(duration: 0.25) : .linear(duration: 0.15)) {
                    guidance = result.guidance
                }
                if changedKind { announce(result.guidance) }
            }
            if !wasReady, guidance.kind == .good { readyFeedback.impactOccurred() }
            if lensAdvice != result.lens { withAnimation(.snappy) { lensAdvice = result.lens } }
        }
        if scene != result.scene { scene = result.scene }

        if settings.autoExposure, !biasIsManual, !holdsManualFocus, let next = result.bias {
            setBias(next)
        }
        if !holdsManualFocus, let focus = result.focus {
            camera.focus(at: focus, manual: false) { [weak self] canFocus in
                Task { @MainActor in
                    guard canFocus else { return }
                    self?.showAutoFocus(at: FrameOrientation.previewPoint(fromNative: focus))
                }
            }
        }
        if settings.showsReadout {
            let light = result.ev100.map { String(format: "EV %.1f", $0) } ?? "EV –"
            readout = "\(result.scene.title) · \(light) · \(Int(result.milliseconds)) ms"
        }
    }

    private func announce(_ guidance: Guidance) {
        guard UIAccessibility.isVoiceOverRunning, !guidance.title.isEmpty else { return }
        let text = [guidance.title, guidance.detail].compactMap { $0 }.joined(separator: ". ")
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    func toggleCoach() {
        settings.coachOn.toggle()
        camera.setAnalysis(enabled: settings.coachOn || settings.autoExposure)
        if !settings.coachOn {
            withAnimation(.snappy) {
                guidance = .none
                lensAdvice = nil
            }
        }
    }

    // MARK: Controls

    func select(_ lens: Lens) {
        zoom = lens.rawValue
        ignoresMeasuredZoomUntil = .now + 0.7
        autoFocusPoint = nil
        camera.setZoom(lens.rawValue, animated: true)
        withAnimation(.snappy) { lensAdvice = nil }
    }

    func pinch(_ magnification: Double) {
        let start = zoomAtPinchStart ?? zoom
        zoomAtPinchStart = start
        zoom = (start * magnification).clamped(facts.minimumZoom, facts.maximumZoom)
        camera.setZoom(zoom, animated: false)
    }

    func endPinch() {
        zoomAtPinchStart = nil
        ignoresMeasuredZoomUntil = .now + 0.4
    }

    func focus(atPreview point: CGPoint) {
        holdsManualFocus = true
        autoFocusPoint = nil
        if settings.autoExposure, !biasIsManual { setBias(0) }
        camera.focus(at: FrameOrientation.nativePoint(fromPreview: point), manual: true) { [weak self] canFocus in
            Task { @MainActor in self?.showReticle(at: point, canFocus: canFocus) }
        }
    }

    private func showReticle(at point: CGPoint, canFocus: Bool) {
        let shown = Reticle(point: point, canFocus: canFocus)
        withAnimation(.snappy(duration: 0.2)) { reticle = shown }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            if reticle?.id == shown.id { withAnimation { reticle = nil } }
        }
    }

    private func showAutoFocus(at point: CGPoint) {
        guard !holdsManualFocus else { return }
        withAnimation(.snappy) { autoFocusPoint = point }
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            if autoFocusPoint == point { withAnimation { autoFocusPoint = nil } }
        }
    }

    private func releaseManualFocus() { holdsManualFocus = false }

    func setManualBias(_ value: Double) {
        biasIsManual = true
        setBias((value * 10).rounded() / 10)
    }

    func returnToAutomaticBias() {
        biasIsManual = false
        setBias(0)
    }

    func exposurePreferenceChanged() {
        returnToAutomaticBias()
        camera.setAnalysis(enabled: settings.coachOn || settings.autoExposure)
    }

    private func setBias(_ value: Double) {
        bias = value.clamped(facts.minimumBias, facts.maximumBias)
        camera.setBias(bias)
    }

    // MARK: Taking a photo

    func takePhoto() {
        guard access == .ready, !isCapturing else { return }
        isCapturing = true
        let scene = self.scene
        camera.capture(
            captureAngle: captureAngle, flash: flash, subjectIsMoving: subjectIsMoving,
            onExposure: { [weak self] in
                Task { @MainActor in self?.blink() }
            },
            completion: { [weak self] result in
                Task { @MainActor in self?.captured(result, scene: scene) }
            }
        )
    }

    private func blink() {
        shutterBlink = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Task {
            // Let one black frame reach the screen before fading back.
            try? await Task.sleep(for: .milliseconds(50))
            withAnimation(.easeOut(duration: 0.18)) { shutterBlink = false }
        }
    }

    private func captured(_ result: Result<Data, Error>, scene: SceneKind) {
        isCapturing = false
        do {
            let shot = try store.add(original: result.get(), scene: scene)
            Task { await finish(shot.id, sceneHint: scene) }
        } catch {
            show(notice: error.localizedDescription)
        }
    }

    /// Saves the original first, so nothing that happens during editing can lose the photo.
    private func finish(_ id: Shot.ID, sceneHint: SceneKind) async {
        let background = UIApplication.shared.beginBackgroundTask(withName: "Finish photo")
        defer { UIApplication.shared.endBackgroundTask(background) }
        await saveOriginal(id)
        await enhance(id, style: .natural)
        await saveEnhanced(id)
    }

    // MARK: Editing and saving

    func enhance(_ id: Shot.ID, style: EditStyle) async {
        guard let shot = store.shot(id) else { return }
        store.update(id) { $0.status = .enhancing }
        do {
            let original = store.originalURL(shot)
            let data = try await Task.detached { try Data(contentsOf: original) }.value
            let result = try await engine.enhance(
                data, style: style, sceneHint: shot.scene, allowsBackgroundBlur: settings.backgroundBlur
            )
            try store.setEnhanced(result, style: style, for: id)
        } catch {
            store.update(id) { $0.status = $0.enhancedName == nil ? .failed : .ready }
            show(notice: error.localizedDescription)
        }
    }

    func saveOriginal(_ id: Shot.ID) async {
        guard let shot = store.shot(id), !shot.originalInPhotos else { return }
        let url = store.originalURL(shot)
        if await save(url, name: Self.fileName(shot, suffix: nil, url: url), date: shot.date) {
            store.update(id) { $0.originalInPhotos = true }
        }
    }

    func saveEnhanced(_ id: Shot.ID) async {
        guard let shot = store.shot(id), shot.status == .ready, !shot.isCurrentStyleInPhotos,
              let url = store.enhancedURL(shot) else { return }
        // One second later than the original, so Photos lists the pair in order.
        let date = shot.date.addingTimeInterval(1)
        if await save(url, name: Self.fileName(shot, suffix: shot.style.rawValue, url: url), date: date) {
            store.update(id) { $0.stylesInPhotos.insert(shot.style) }
        }
    }

    private func save(_ url: URL, name: String, date: Date) async -> Bool {
        do {
            try await PhotosSaver.save(url, name: name, date: date)
            return true
        } catch {
            show(notice: error.localizedDescription)
            return false
        }
    }

    private static func fileName(_ shot: Shot, suffix: String?, url: URL) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let parts = ["Kadr", formatter.string(from: shot.date), suffix].compactMap { $0 }
        return parts.joined(separator: "-") + "." + url.pathExtension
    }

    func show(notice text: String) {
        withAnimation(.snappy) { notice = text }
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { withAnimation { notice = nil } }
        }
    }
}
