import CoreGraphics
import Foundation

/// One instruction for the photographer.
struct Guidance: Equatable, Sendable {
    enum Kind: String, Sendable {
        case none, good
        case tooDark, level
        case edgeCut, headCut, feetCut
        case stepBack, stepCloser
        case tooMuchHeadroom, place
        case lowerPhone, raisePhone
        case backlit, distraction, busyBackground, horizonCentered
    }

    enum Arrow: Sendable {
        /// Turn the camera this way.
        case left, right, up, down
        case closer, back
        case lowerPhone, raisePhone
        case rotateClockwise, rotateCounterclockwise
    }

    var kind: Kind
    var title = ""
    var detail: String?
    var arrow: Arrow?
    /// Where the subject is now and where it should be, in the upright frame.
    var subject: CGPoint?
    var target: CGPoint?
    /// Area to outline, in the upright frame.
    var highlight: CGRect?

    static let none = Guidance(kind: .none)
    static let good = Guidance(kind: .good, title: "Good frame", detail: "Take the photo")
}

/// Turns measurements into the single most useful instruction.
///
/// Rules run from "the photo would be ruined" to "the photo could be nicer", and the first match wins.
struct CompositionCoach: Sendable {
    /// True when a wider lens is available and suits the light, so "try 0.5×" is honest advice.
    var canGoWider = false

    func advise(_ reading: SceneReading) -> Guidance {
        let subject = Subject.find(in: reading)

        if reading.isVeryDark {
            return Guidance(kind: .tooDark, title: "Too dark", detail: "Find more light or use the flash")
        }
        if let cut = cutOff(reading, subject) { return cut }
        // A moving subject leaves no time for fine adjustments.
        if reading.subjectIsMoving { return .none }
        if let level = self.level(reading) { return level }
        if let distance = self.distance(reading, subject) { return distance }
        if let placement = self.placement(reading, subject) { return placement }
        if let angle = cameraAngle(reading, subject) { return angle }
        if let distraction = self.distraction(reading, subject) { return distraction }
        if let light = self.light(reading, subject) { return light }
        if let horizon = self.horizon(reading, subject) { return horizon }
        if subject == nil && !reading.scene.isWideView { return .none }
        return .good
    }

    // MARK: Rules

    private func level(_ reading: SceneReading) -> Guidance? {
        // Beyond 14 degrees the tilt is probably on purpose. Pointing far up or down makes roll meaningless.
        guard abs(reading.pitch) < 55, abs(reading.roll) > 2.2, abs(reading.roll) < 14 else { return nil }
        let clockwise = reading.roll < 0
        let degrees = Int(abs(reading.roll).rounded())
        return Guidance(
            kind: .level,
            title: "Level the phone",
            detail: "Rotate \(degrees)° \(clockwise ? "right" : "left")",
            arrow: clockwise ? .rotateClockwise : .rotateCounterclockwise
        )
    }

    private func cutOff(_ reading: SceneReading, _ subject: Subject?) -> Guidance? {
        guard let subject, subject.isHuman else { return nil }
        let heads = reading.faces.map { face in
            // Face boxes stop at the forehead, so leave room for hair.
            CGRect(x: face.minX, y: face.minY - face.height * 0.22,
                   width: face.width, height: face.height * 1.22)
        }.filter { $0.height > 0.04 }
        guard !heads.isEmpty else {
            return wideCut(reading, subject)
        }

        let box = CGRect.enclosing(heads)
        let left = box.minX < 0.015
        let right = box.maxX > 0.985
        if left && right { return widen(subject.kind == .group ? "Fit everyone in" : "Too close") }
        if left || right {
            return Guidance(
                kind: .edgeCut,
                title: left ? "Turn left" : "Turn right",
                detail: subject.kind == .group ? "Someone is cut off" : "The face is cut off",
                arrow: left ? .left : .right,
                subject: subject.focus
            )
        }
        if box.minY < -0.005 {
            if subject.faceHeight > 0.5 { return widen("Too close") }
            return Guidance(kind: .headCut, title: "Tilt up", detail: "The head is cut off", arrow: .up,
                            subject: subject.focus)
        }
        return feetCut(reading, subject)
    }

    private func wideCut(_ reading: SceneReading, _ subject: Subject) -> Guidance? {
        guard subject.rect.minX < 0.01, subject.rect.maxX > 0.99, subject.kind == .group else { return nil }
        return widen("Fit everyone in")
    }

    /// Cropping just above the shoes looks like a mistake. Cropping at the waist does not.
    private func feetCut(_ reading: SceneReading, _ subject: Subject) -> Guidance? {
        guard subject.kind == .face, subject.faceHeight > 0.03, subject.rect.maxY > 0.985 else { return nil }
        let visibleHeads = Double(subject.rect.height) / (subject.faceHeight * 1.22)
        guard visibleHeads > 5.4, visibleHeads < 6.8 else { return nil }
        return Guidance(kind: .feetCut, title: "Tilt down", detail: "Include the feet", arrow: .down,
                        subject: subject.focus)
    }

    private func widen(_ title: String) -> Guidance {
        Guidance(kind: .stepBack, title: title,
                 detail: canGoWider ? "Step back or switch to 0.5×" : "Step back", arrow: .back)
    }

    private func distance(_ reading: SceneReading, _ subject: Subject?) -> Guidance? {
        guard let subject else { return nil }
        if subject.faceHeight > 0.62 || (!subject.isHuman && subject.rect.area > 0.86) {
            return Guidance(kind: .stepBack, title: "Step back", detail: "The subject fills the frame",
                            arrow: .back)
        }
        guard !reading.scene.isWideView, reading.scene != .document else { return nil }
        let tooSmall = subject.isHuman
            ? subject.rect.height < 0.28 && subject.faceHeight < 0.05
            : subject.rect.area < 0.03
        guard tooSmall else { return nil }
        return Guidance(
            kind: .stepCloser, title: "Step closer",
            detail: reading.zoom < 0.9 ? "Or switch to 1×" : "The subject is small",
            arrow: .closer, highlight: subject.rect
        )
    }

    private func placement(_ reading: SceneReading, _ subject: Subject?) -> Guidance? {
        guard let subject, reading.scene != .document else { return nil }
        let target = Self.target(for: subject)
        let dx = Double(target.x - subject.focus.x)
        let dy = Double(target.y - subject.focus.y)

        if subject.isHuman, dy < -0.17 {
            // The subject has to rise in the frame, which means pointing the camera down.
            return Guidance(kind: .tooMuchHeadroom, title: "Tilt down", detail: "Too much space above",
                            arrow: .down, subject: subject.focus, target: target)
        }
        let toleranceX = 0.09
        let toleranceY = subject.isHuman ? 0.17 : 0.13
        let missX = abs(dx) - toleranceX
        let missY = abs(dy) - toleranceY
        guard max(missX, missY) > 0 else { return nil }
        if missX >= missY {
            // To move the subject left in the frame, the camera turns right.
            let right = dx < 0
            return Guidance(kind: .place, title: right ? "Turn right" : "Turn left",
                            detail: "Line up the dot with the ring", arrow: right ? .right : .left,
                            subject: subject.focus, target: target)
        }
        let down = dy < 0
        return Guidance(kind: .place, title: down ? "Tilt down" : "Tilt up",
                        detail: "Line up the dot with the ring", arrow: down ? .down : .up,
                        subject: subject.focus, target: target)
    }

    /// The nearest strong position: center or a third across, and a height that suits the subject.
    static func target(for subject: Subject) -> CGPoint {
        let thirds: [CGFloat] = [1.0 / 3, 0.5, 2.0 / 3]
        let centered = subject.rect.width > 0.5 || subject.kind == .group
        let x = centered ? 0.5 : thirds.min { abs($0 - subject.focus.x) < abs($1 - subject.focus.x) }!
        let y: CGFloat
        if subject.isHuman {
            y = subject.faceHeight > 0.3 ? 0.42 : 0.36
        } else if subject.rect.height > 0.5 {
            y = 0.5
        } else {
            y = thirds.min { abs($0 - subject.focus.y) < abs($1 - subject.focus.y) }!
        }
        return CGPoint(x: x, y: y)
    }

    private func cameraAngle(_ reading: SceneReading, _ subject: Subject?) -> Guidance? {
        guard let subject else { return nil }
        let close = subject.faceHeight > 0.09 || (subject.kind == .animal && subject.rect.area > 0.12)
        guard close else { return nil }
        if reading.pitch > 27, reading.pitch < 70 {
            return Guidance(kind: .lowerPhone, title: "Lower the phone", detail: "Shoot from eye level",
                            arrow: .lowerPhone)
        }
        if reading.pitch < -22, reading.pitch > -70 {
            return Guidance(kind: .raisePhone, title: "Raise the phone", detail: "Shoot from eye level",
                            arrow: .raisePhone)
        }
        return nil
    }

    private func distraction(_ reading: SceneReading, _ subject: Subject?) -> Guidance? {
        guard let subject else { return nil }
        if let found = DistractionFinder.find(in: reading, subject: subject) {
            let onLeft = found.side == .left
            return Guidance(
                kind: .distraction,
                title: onLeft ? "Step right" : "Step left",
                detail: found.kind.explanation,
                arrow: onLeft ? .right : .left,
                highlight: found.rect
            )
        }
        guard subject.isHuman || subject.kind == .animal, subject.rect.area < 0.45,
              let background = reading.grid.meanDetail(outside: subject.rect), background > 0.085
        else { return nil }
        return Guidance(kind: .busyBackground, title: "Busy background",
                        detail: "Step closer or pick a plainer spot", arrow: .closer)
    }

    private func light(_ reading: SceneReading, _ subject: Subject?) -> Guidance? {
        guard let subject, subject.isHuman,
              let on = reading.grid.meanLuma(inside: subject.rect),
              let behind = reading.grid.meanLuma(outside: subject.rect),
              on < 0.34, behind - on > 0.25
        else { return nil }
        return Guidance(kind: .backlit, title: "Light is behind them", detail: "Move so it falls on the face")
    }

    private func horizon(_ reading: SceneReading, _ subject: Subject?) -> Guidance? {
        guard reading.scene.isWideView, subject?.isHuman != true,
              let line = reading.grid.horizon(), line > 0.43, line < 0.57
        else { return nil }
        let sky = reading.grid.meanDetail(inside: CGRect(x: 0, y: 0, width: 1, height: line)) ?? 0
        let land = reading.grid.meanDetail(inside: CGRect(x: 0, y: line, width: 1, height: 1 - line)) ?? 0
        // Give more room to whichever half has more going on.
        let favorLand = land >= sky
        return Guidance(
            kind: .horizonCentered,
            title: favorLand ? "Tilt down" : "Tilt up",
            detail: favorLand ? "Show more foreground" : "Show more sky",
            arrow: favorLand ? .down : .up,
            subject: CGPoint(x: 0.5, y: line),
            target: CGPoint(x: 0.5, y: favorLand ? 1.0 / 3 : 2.0 / 3)
        )
    }
}

struct Distraction: Equatable, Sendable {
    enum Kind: Sendable {
        case person, object, brightSpot
        var explanation: String {
            switch self {
            case .person: return "Someone is in the background"
            case .object: return "Something is poking into the edge"
            case .brightSpot: return "A bright spot pulls the eye away"
            }
        }
    }
    enum Side: Sendable { case left, right }
    var kind: Kind
    var rect: CGRect
    var side: Side
}

/// Finds things near the edges that compete with the subject.
/// It knows where they are, not what they are called.
enum DistractionFinder {
    static func find(in reading: SceneReading, subject: Subject) -> Distraction? {
        func side(_ rect: CGRect) -> Distraction.Side { rect.midX < subject.rect.midX ? .left : .right }

        if subject.kind == .face || subject.kind == .person {
            let largest = subject.rect.area * 0.4
            let bystander = reading.people.first { person in
                let apart = person.overlap(with: subject.rect) < 0.1
                let sized = person.area > 0.008 && person.area < largest
                let nearEdge = person.minX < 0.12 || person.maxX > 0.88
                return apart && sized && nearEdge
            }
            if let bystander { return Distraction(kind: .person, rect: bystander, side: side(bystander)) }
        }

        let intruder = reading.objects.first { object in
            let touchesEdge = object.minX < 0.02 || object.maxX > 0.98
            let sized = object.area > 0.004 && object.area < 0.12 && object.width < 0.3
            let apart = object.overlap(with: subject.rect) < 0.1
            return touchesEdge && sized && apart
        }
        if let intruder { return Distraction(kind: .object, rect: intruder, side: side(intruder)) }

        return brightSpot(in: reading.grid, subject: subject)
    }

    private static func brightSpot(in grid: LumaGrid, subject: Subject) -> Distraction? {
        guard grid.meanLuma < 0.55 else { return nil }
        let band = max(2, grid.columns / 7)
        for side in [Distraction.Side.left, .right] {
            let columns = side == .left ? Array(0..<band) : Array((grid.columns - band)..<grid.columns)
            var cells: [CGRect] = []
            for row in 0..<grid.rows {
                for column in columns where grid.luma[row * grid.columns + column] > 0.92 {
                    let cell = CGRect(
                        x: CGFloat(column) / CGFloat(grid.columns), y: CGFloat(row) / CGFloat(grid.rows),
                        width: 1 / CGFloat(grid.columns), height: 1 / CGFloat(grid.rows)
                    )
                    if !cell.intersects(subject.rect) { cells.append(cell) }
                }
            }
            let share = Double(cells.count) / Double(columns.count * grid.rows)
            // A handful of cells is a lamp or window. A whole bright side is just the background.
            if cells.count >= 3, share < 0.4 {
                return Distraction(kind: .brightSpot, rect: CGRect.enclosing(cells), side: side)
            }
        }
        return nil
    }
}

/// Keeps instructions from flickering: a new one must persist before it replaces the old one.
struct GuidanceSmoother: Sendable {
    var confirmAfter: TimeInterval = 0.45
    var holdFor: TimeInterval = 1.1

    private(set) var shown = Guidance.none
    private var shownSince: TimeInterval = -.infinity
    private var candidate = Guidance.none
    private var candidateSince: TimeInterval = -.infinity

    init() {}

    mutating func push(_ next: Guidance, at time: TimeInterval) -> Guidance {
        if next.kind == shown.kind && next.arrow == shown.arrow {
            // Same advice with fresher positions.
            shown = next
            candidate = next
            candidateSince = time
            return shown
        }
        if next.kind != candidate.kind || next.arrow != candidate.arrow {
            candidateSince = time
        }
        candidate = next
        let confirmed = time - candidateSince >= confirmAfter
        let heldLongEnough = shown.kind == .none || time - shownSince >= holdFor
        if confirmed && heldLongEnough {
            shown = next
            shownSince = time
        }
        return shown
    }

    mutating func reset() { self = GuidanceSmoother() }
}

/// Estimates how fast the subject crosses the frame.
struct SubjectTracker: Sendable {
    private var last: (point: CGPoint, time: TimeInterval)?
    private(set) var speed = 0.0

    init() {}

    mutating func update(_ point: CGPoint?, at time: TimeInterval) -> Double {
        guard let point else {
            last = nil
            speed *= 0.5
            return speed
        }
        if let last, time > last.time, time - last.time < 0.8 {
            let distance = hypot(Double(point.x - last.point.x), Double(point.y - last.point.y))
            // A jump across half the frame is a different subject, not motion.
            let instant = distance > 0.5 ? 0 : distance / (time - last.time)
            speed = speed * 0.55 + instant * 0.45
        }
        last = (point, time)
        return speed
    }
}
