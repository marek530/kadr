import CoreGraphics
import ImageIO

/// How the phone is held, named by the rotation the camera needs to produce an upright picture.
///
/// Three coordinate systems are used in the app. All run 0...1 with the origin at the top left.
/// - native: the sensor's own landscape frame, which is also what focus points use
/// - upright: the picture as the photographer sees it, however the phone is held
/// - preview: the on-screen viewfinder, which always stays in portrait
enum FrameOrientation: Int, Codable, CaseIterable, Sendable {
    case landscapeLeft = 0
    case portrait = 90
    case landscapeRight = 180
    case upsideDown = 270

    init(captureAngle: CGFloat) {
        let degrees = ((Int(captureAngle.rounded()) % 360) + 360) % 360
        let quarter = ((degrees + 45) / 90) % 4
        self = FrameOrientation(rawValue: quarter * 90) ?? .portrait
    }

    var exif: CGImagePropertyOrientation {
        switch self {
        case .landscapeLeft: return .up
        case .portrait: return .right
        case .landscapeRight: return .down
        case .upsideDown: return .left
        }
    }

    var isPortrait: Bool { self == .portrait || self == .upsideDown }

    /// Clockwise rotation that makes on-screen text read upright.
    var interfaceRotation: Double { 90 - Double(rawValue) }

    func nativePoint(fromUpright p: CGPoint) -> CGPoint {
        switch self {
        case .landscapeLeft: return p
        case .portrait: return CGPoint(x: p.y, y: 1 - p.x)
        case .landscapeRight: return CGPoint(x: 1 - p.x, y: 1 - p.y)
        case .upsideDown: return CGPoint(x: 1 - p.y, y: p.x)
        }
    }

    func previewPoint(fromUpright p: CGPoint) -> CGPoint {
        Self.previewPoint(fromNative: nativePoint(fromUpright: p))
    }

    func previewRect(fromUpright r: CGRect) -> CGRect {
        let a = previewPoint(fromUpright: CGPoint(x: r.minX, y: r.minY))
        let b = previewPoint(fromUpright: CGPoint(x: r.maxX, y: r.maxY))
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    static func previewPoint(fromNative n: CGPoint) -> CGPoint {
        CGPoint(x: 1 - n.y, y: n.x)
    }

    static func nativePoint(fromPreview p: CGPoint) -> CGPoint {
        CGPoint(x: p.y, y: 1 - p.x)
    }
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
    var area: Double { isNull || isEmpty ? 0 : Double(width * height) }

    /// Vision reports rectangles from the bottom left. The app uses the top left everywhere.
    var flippedVertically: CGRect {
        CGRect(x: minX, y: 1 - maxY, width: width, height: height)
    }

    /// Share of this rectangle that lies inside the other one.
    func overlap(with other: CGRect) -> Double {
        area <= 0 ? 0 : intersection(other).area / area
    }

    static func enclosing(_ rects: [CGRect]) -> CGRect {
        rects.dropFirst().reduce(rects.first ?? .null) { $0.union($1) }
    }
}

extension Comparable {
    func clamped(_ low: Self, _ high: Self) -> Self { min(max(self, low), high) }
}
