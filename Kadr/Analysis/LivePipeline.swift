import CoreGraphics
import CoreVideo
import Foundation

/// Camera state sampled together with a frame.
struct CameraState: Sendable {
    var zoom = 1.0
    var bias = 0.0
    var ev100: Double?
    var iso = 0.0
    var ultraWideAvailable = false
    var isAdjustingExposure = false
}

struct LiveResult: Sendable {
    var guidance: Guidance
    var lens: LensAdvice?
    var scene: SceneKind
    var orientation: FrameOrientation
    /// New exposure compensation to apply, if any.
    var bias: Double?
    /// New focus point in the sensor's frame, if any.
    var focus: CGPoint?
    var subjectIsMoving: Bool
    var zoom: Double
    var ev100: Double?
    var milliseconds: Double
}

/// Everything that happens to one live frame, in order. Confined to the camera's analysis queue.
final class LivePipeline {
    private let analyzer = FrameAnalyzer()
    private let zoomAdvisor = ZoomAdvisor()
    private let exposureAdvisor = ExposureAdvisor()
    private var focusAdvisor = FocusAdvisor()
    private var smoother = GuidanceSmoother()
    private var tracker = SubjectTracker()
    private var lastExposureChange: TimeInterval = -.infinity
    private var lens: (advice: LensAdvice?, since: TimeInterval) = (nil, -.infinity)
    private var shownLens: LensAdvice?
    private var lastZoom = 1.0

    func process(
        _ buffer: CVPixelBuffer, camera: CameraState, motion: MotionSample, orientation: FrameOrientation
    ) -> LiveResult {
        let start = ProcessInfo.processInfo.systemUptime
        if abs(camera.zoom - lastZoom) > 0.2 {
            focusAdvisor.forget()
            lastZoom = camera.zoom
        }

        var reading = analyzer.read(buffer, orientation: orientation, ev100: camera.ev100)
        reading.time = start
        reading.roll = motion.rollFromLevel
        reading.pitch = motion.pitch
        reading.cameraMotion = motion.rotationRate
        reading.zoom = camera.zoom
        let subject = Subject.find(in: reading)
        reading.subjectSpeed = tracker.update(subject?.focus, at: start)

        let lensAdvice = steadyLens(
            zoomAdvisor.advise(reading, subject: subject, ultraWideAvailable: camera.ultraWideAvailable),
            at: start
        )
        let coach = CompositionCoach(
            canGoWider: camera.ultraWideAvailable && camera.zoom >= 0.95 && !reading.isDark
        )
        let guidance = smoother.push(coach.advise(reading), at: start)

        var bias: Double?
        if !camera.isAdjustingExposure, start - lastExposureChange > 0.7 {
            bias = exposureAdvisor.nextBias(current: camera.bias, reading: reading, subject: subject)
            if bias != nil { lastExposureChange = start }
        }
        let focus = focusAdvisor.nextPoint(subject: subject, at: start)

        return LiveResult(
            guidance: guidance,
            lens: lensAdvice,
            scene: reading.scene,
            orientation: orientation,
            bias: bias,
            focus: focus.map { orientation.nativePoint(fromUpright: $0) },
            subjectIsMoving: reading.subjectIsMoving,
            zoom: camera.zoom,
            ev100: camera.ev100,
            milliseconds: (ProcessInfo.processInfo.systemUptime - start) * 1000
        )
    }

    /// A lens suggestion has to hold for most of a second before it is shown or withdrawn.
    private func steadyLens(_ next: LensAdvice?, at time: TimeInterval) -> LensAdvice? {
        if next != lens.advice { lens = (next, time) }
        if time - lens.since > 0.8 { shownLens = next }
        return shownLens
    }
}
