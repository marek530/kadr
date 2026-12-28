import CoreGraphics
import Foundation

/// The two rear lenses on an iPhone 11. There is no telephoto.
enum Lens: Double, CaseIterable, Identifiable, Sendable {
    case ultraWide = 0.5
    case wide = 1

    var id: Double { rawValue }
    var label: String { self == .ultraWide ? "0.5" : "1" }
}

struct LensAdvice: Equatable, Sendable {
    var lens: Lens
    var reason: String
}

struct ZoomAdvisor: Sendable {
    /// Returns a lens only when it would clearly beat the current one.
    func advise(_ reading: SceneReading, subject: Subject?, ultraWideAvailable: Bool) -> LensAdvice? {
        let onUltraWide = reading.zoom < 0.95
        if onUltraWide {
            if reading.isDark { return LensAdvice(lens: .wide, reason: "1× is cleaner in low light") }
            if let subject {
                if subject.faceHeight > 0.12 {
                    return LensAdvice(lens: .wide, reason: "0.5× stretches faces up close")
                }
                if subject.isHuman, nearEdge(subject.rect), subject.faceHeight > 0.05 {
                    return LensAdvice(lens: .wide, reason: "0.5× stretches people near the edges")
                }
                if reading.scene == .food || reading.scene == .document {
                    return LensAdvice(lens: .wide, reason: "0.5× can't focus up close")
                }
                if !reading.scene.isWideView, subject.rect.area < 0.06 {
                    return LensAdvice(lens: .wide, reason: "The subject is small at 0.5×")
                }
            }
            return nil
        }

        if reading.zoom > 1.05 {
            return LensAdvice(lens: .wide, reason: "Digital zoom loses detail, step closer instead")
        }
        guard ultraWideAvailable, !reading.isDark else { return nil }
        if let subject, subject.kind == .group, subject.faceHeight < 0.2,
           subject.rect.minX < 0.02, subject.rect.maxX > 0.98 {
            return LensAdvice(lens: .ultraWide, reason: "Fits the whole group")
        }
        let nobodyClose = (subject?.faceHeight ?? 0) < 0.05
        if nobodyClose, reading.scene == .building, (subject?.rect.area ?? 0) > 0.7 {
            return LensAdvice(lens: .ultraWide, reason: "Fits the whole building")
        }
        if nobodyClose, reading.scene == .landscape || reading.scene == .snow, subject?.isHuman != true,
           (reading.ev100 ?? 0) > 9 {
            return LensAdvice(lens: .ultraWide, reason: "Takes in the whole view")
        }
        return nil
    }

    private func nearEdge(_ rect: CGRect) -> Bool { rect.minX < 0.08 || rect.maxX > 0.92 }
}

/// Nudges exposure compensation so the subject, not just the average, is well exposed.
struct ExposureAdvisor: Sendable {
    static let limits: ClosedRange<Double> = -1.5...1.3

    /// Returns a new compensation value, or nil when the current one is already right.
    func nextBias(current: Double, reading: SceneReading, subject: Subject?) -> Double? {
        let overall = reading.grid.meanLuma
        var measured = overall
        if let subject, subject.isHuman || subject.kind == .animal,
           let onSubject = reading.grid.meanLuma(inside: subject.rect) {
            measured = onSubject * 0.65 + overall * 0.35
        }
        let target: Double
        switch reading.scene {
        case .night: target = 0.30
        case .sunset: target = 0.36
        case .snow, .document: target = 0.60
        default: target = 0.45
        }
        var change = 0.5 * log2(ColorMath.decode(target) / max(ColorMath.decode(measured), 0.002))
        // Blown highlights can't be recovered later. Lifted shadows can.
        let protects = subject?.isHuman != true
        let allowance = protects ? 0.03 : 0.12
        if reading.clipped > allowance { change -= min((reading.clipped - allowance) * 5, 0.6) }

        let next = (current + change * 0.6).clamped(Self.limits.lowerBound, Self.limits.upperBound)
        guard abs(next - current) >= 0.12 else { return nil }
        return (next * 10).rounded() / 10
    }
}

/// Picks the spot that should be sharp.
struct FocusAdvisor: Sendable {
    private var current: CGPoint?
    private var changedAt: TimeInterval = -.infinity

    init() {}

    /// Returns a new point in the upright frame only when the subject has moved enough to matter.
    mutating func nextPoint(subject: Subject?, at time: TimeInterval) -> CGPoint? {
        guard let subject, time - changedAt > 1.2 else { return nil }
        if let current, hypot(current.x - subject.focus.x, current.y - subject.focus.y) < 0.12 { return nil }
        current = subject.focus
        changedAt = time
        return subject.focus
    }

    mutating func forget() {
        current = nil
        changedAt = -.infinity
    }
}
