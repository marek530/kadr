import SwiftUI

/// Draws the coach's instruction over the live picture. Everything turns with the phone.
struct GuidanceOverlay: View {
    let guidance: Guidance
    let orientation: FrameOrientation

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                if guidance.kind == .good {
                    FrameCorners()
                        .stroke(Theme.ready, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                        .padding(14)
                        .transition(.scale(scale: 1.04).combined(with: .opacity))
                }
                if let highlight = guidance.highlight {
                    let rect = orientation.previewRect(fromUpright: highlight)
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Theme.action, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                        .frame(width: max(rect.width * size.width, 24), height: max(rect.height * size.height, 24))
                        .position(x: rect.midX * size.width, y: rect.midY * size.height)
                }
                if let subject = guidance.subject, let target = guidance.target {
                    AlignmentMarker(from: place(subject, in: size), to: place(target, in: size))
                }
                if let direction = guidance.arrow?.direction {
                    Chevrons()
                        .rotationEffect(.degrees(direction.angle + orientation.interfaceRotation))
                        .position(place(direction.anchor, in: size))
                }
                if guidance.kind != .none {
                    GuidancePill(guidance: guidance)
                        .rotationEffect(.degrees(orientation.interfaceRotation))
                        .position(place(CGPoint(x: 0.5, y: orientation.isPortrait ? 0.08 : 0.11), in: size))
                        .transition(.opacity)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func place(_ upright: CGPoint, in size: CGSize) -> CGPoint {
        let p = orientation.previewPoint(fromUpright: upright)
        return CGPoint(x: p.x * size.width, y: p.y * size.height)
    }
}

extension Guidance.Arrow {
    /// Screen direction for instructions about turning the camera. Others have no edge arrow.
    var direction: (angle: Double, anchor: CGPoint)? {
        switch self {
        case .right: return (0, CGPoint(x: 0.91, y: 0.5))
        case .down: return (90, CGPoint(x: 0.5, y: 0.92))
        case .left: return (180, CGPoint(x: 0.09, y: 0.5))
        case .up: return (270, CGPoint(x: 0.5, y: 0.22))
        case .closer, .back, .lowerPhone, .raisePhone, .rotateClockwise, .rotateCounterclockwise: return nil
        }
    }

    var symbol: String {
        switch self {
        case .left: return "arrow.left"
        case .right: return "arrow.right"
        case .up: return "arrow.up"
        case .down: return "arrow.down"
        case .closer: return "arrow.down.right.and.arrow.up.left"
        case .back: return "arrow.up.left.and.arrow.down.right"
        case .lowerPhone: return "arrow.down.to.line"
        case .raisePhone: return "arrow.up.to.line"
        case .rotateClockwise: return "arrow.clockwise"
        case .rotateCounterclockwise: return "arrow.counterclockwise"
        }
    }
}

struct GuidancePill: View {
    let guidance: Guidance

    private var isReady: Bool { guidance.kind == .good }
    private var symbol: String {
        if isReady { return "checkmark" }
        if let arrow = guidance.arrow { return arrow.symbol }
        return guidance.kind == .tooDark ? "moon.fill" : "sun.max.fill"
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(isReady ? Theme.ready : Theme.action)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(guidance.title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                if let detail = guidance.detail {
                    Text(detail)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 18)
        .padding(.vertical, 8)
        .background(.black.opacity(0.62), in: Capsule())
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// A dot on the subject and a ring where it belongs. Lining them up is the whole instruction.
private struct AlignmentMarker: View {
    let from: CGPoint
    let to: CGPoint

    var body: some View {
        ZStack {
            Path { path in
                path.move(to: from)
                path.addLine(to: to)
            }
            .stroke(Theme.action.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [3, 5]))
            Circle()
                .stroke(Theme.action, lineWidth: 2.5)
                .background(Circle().fill(.black.opacity(0.15)))
                .frame(width: 44, height: 44)
                .position(to)
            Circle()
                .fill(.white)
                .shadow(color: .black.opacity(0.5), radius: 3)
                .frame(width: 14, height: 14)
                .position(from)
        }
    }
}

private struct Chevrons: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            row(lit: 2)
        } else {
            PhaseAnimator([0, 1, 2]) { phase in
                row(lit: phase)
            } animation: { _ in .easeInOut(duration: 0.28) }
        }
    }

    private func row(lit: Int) -> some View {
        HStack(spacing: -4) {
            ForEach(0..<3, id: \.self) { index in
                Image(systemName: "chevron.right")
                    .font(.system(size: 26, weight: .heavy))
                    .opacity(index == lit ? 1 : 0.4)
            }
        }
        .foregroundStyle(Theme.action)
        .shadow(color: .black.opacity(0.55), radius: 4)
    }
}

/// Four corner brackets.
struct FrameCorners: Shape {
    var length: CGFloat = 34
    var radius: CGFloat = 14

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let corners: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: rect.minX, y: rect.minY), 1, 1),
            (CGPoint(x: rect.maxX, y: rect.minY), -1, 1),
            (CGPoint(x: rect.maxX, y: rect.maxY), -1, -1),
            (CGPoint(x: rect.minX, y: rect.maxY), 1, -1)
        ]
        for (corner, dx, dy) in corners {
            path.move(to: CGPoint(x: corner.x, y: corner.y + dy * length))
            path.addLine(to: CGPoint(x: corner.x, y: corner.y + dy * radius))
            path.addQuadCurve(to: CGPoint(x: corner.x + dx * radius, y: corner.y), control: corner)
            path.addLine(to: CGPoint(x: corner.x + dx * length, y: corner.y))
        }
        return path
    }
}

struct ThirdsGrid: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let thirds: [CGFloat] = [1.0 / 3, 2.0 / 3]
        for third in thirds {
            let x = rect.minX + rect.width * third
            let y = rect.minY + rect.height * third
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
            path.move(to: CGPoint(x: rect.minX, y: y))
            path.addLine(to: CGPoint(x: rect.maxX, y: y))
        }
        return path
    }
}

/// A line that stays parallel to the real horizon.
struct LevelLine: View {
    @ObservedObject var level: LevelModel

    var body: some View {
        let roll = level.sample.rollFromLevel
        let isLevel = abs(roll) < 0.8
        let visible = abs(level.sample.pitch) < 55 && abs(roll) < 14 && !isLevel
        ZStack {
            Rectangle()
                .fill(.white.opacity(0.45))
                .frame(width: 130, height: 1)
                .rotationEffect(.degrees(-(level.sample.lean - roll)))
            Rectangle()
                .fill(Theme.action)
                .frame(width: 84, height: 2)
                .rotationEffect(.degrees(-level.sample.lean))
        }
        .opacity(visible ? 1 : 0)
        .animation(.easeOut(duration: 0.2), value: visible)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
