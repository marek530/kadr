import CoreMotion
import Foundation

struct MotionSample: Sendable, Equatable {
    /// Clockwise lean of the phone in degrees, -180...180. Zero is upright portrait.
    var lean = 0.0
    /// Positive when the camera points down.
    var pitch = 0.0
    /// Radians per second.
    var rotationRate = 0.0

    /// Degrees away from the nearest quarter turn, so it works in portrait and landscape alike.
    var rollFromLevel: Double { lean - (lean / 90).rounded() * 90 }

    init() {}

    /// Gravity in the phone's own axes: x to the right edge, y to the top edge, z out of the screen.
    init(gravityX x: Double, y: Double, z: Double, rotationRate: Double) {
        lean = atan2(x, -y) * 180 / .pi
        pitch = asin(min(max(-z, -1), 1)) * 180 / .pi
        self.rotationRate = rotationRate
    }
}

/// Shares a value between queues.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); defer { lock.unlock() }; stored = newValue }
    }
}

final class MotionReader {
    let latest = Locked(MotionSample())
    /// Called on the main queue about 20 times a second.
    var onSample: ((MotionSample) -> Void)?

    private let manager = CMMotionManager()

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 20
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let motion else { return }
            let rate = motion.rotationRate
            let sample = MotionSample(
                gravityX: motion.gravity.x, y: motion.gravity.y, z: motion.gravity.z,
                rotationRate: (rate.x * rate.x + rate.y * rate.y + rate.z * rate.z).squareRoot()
            )
            self.latest.value = sample
            self.onSample?(sample)
        }
    }

    func stop() { manager.stopDeviceMotionUpdates() }
}
