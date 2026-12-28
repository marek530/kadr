import CoreGraphics
import XCTest
@testable import Kadr

final class CoachTests: XCTestCase {
    private let coach = CompositionCoach(canGoWider: true)

    private func portrait(face: CGRect, body: CGRect? = nil) -> SceneReading {
        var reading = SceneReading()
        reading.scene = .portrait
        reading.faces = [face]
        reading.people = body.map { [$0] } ?? []
        reading.ev100 = 9
        return reading
    }

    func testWellFramedPortraitIsReady() {
        let reading = portrait(face: CGRect(x: 0.40, y: 0.26, width: 0.2, height: 0.2))
        XCTAssertEqual(coach.advise(reading).kind, .good)
    }

    func testFaceLeavingOnTheLeftTurnsCameraLeft() {
        let advice = coach.advise(portrait(face: CGRect(x: 0, y: 0.3, width: 0.2, height: 0.2)))
        XCTAssertEqual(advice.kind, .edgeCut)
        XCTAssertEqual(advice.arrow, .left)
    }

    func testCutHeadTiltsUp() {
        let advice = coach.advise(portrait(face: CGRect(x: 0.4, y: 0, width: 0.2, height: 0.2)))
        XCTAssertEqual(advice.kind, .headCut)
        XCTAssertEqual(advice.arrow, .up)
    }

    func testTooMuchHeadroomTiltsDown() {
        let advice = coach.advise(portrait(face: CGRect(x: 0.4, y: 0.6, width: 0.2, height: 0.2)))
        XCTAssertEqual(advice.kind, .tooMuchHeadroom)
        XCTAssertEqual(advice.arrow, .down)
    }

    func testGroupWiderThanFrameStepsBack() {
        var reading = SceneReading()
        reading.scene = .group
        reading.ev100 = 9
        reading.faces = [0, 0.4, 0.86].map { CGRect(x: $0, y: 0.3, width: 0.14, height: 0.14) }
        let advice = coach.advise(reading)
        XCTAssertEqual(advice.kind, .stepBack)
        XCTAssertEqual(advice.detail, "Step back or switch to 0.5×")
        XCTAssertEqual(CompositionCoach(canGoWider: false).advise(reading).detail, "Step back")
    }

    func testFeetCut() {
        let face = CGRect(x: 0.46, y: 0.22, width: 0.08, height: 0.1)
        let body = CGRect(x: 0.35, y: 0.2, width: 0.3, height: 0.8)
        let advice = coach.advise(portrait(face: face, body: body))
        XCTAssertEqual(advice.kind, .feetCut)
        XCTAssertEqual(advice.arrow, .down)
    }

    func testTiltedPhoneIsLeveledTheRightWay() {
        var reading = portrait(face: CGRect(x: 0.40, y: 0.26, width: 0.2, height: 0.2))
        reading.roll = 5
        XCTAssertEqual(coach.advise(reading).arrow, .rotateCounterclockwise)
        reading.roll = -5
        XCTAssertEqual(coach.advise(reading).arrow, .rotateClockwise)
        reading.roll = 25
        XCTAssertNotEqual(coach.advise(reading).kind, .level, "A strong tilt is a choice")
    }

    /// Following the advice has to bring the subject closer to the ring, never farther away.
    func testFollowingPlacementAdviceConverges() {
        for start in [CGPoint(x: 0.15, y: 0.5), CGPoint(x: 0.85, y: 0.5), CGPoint(x: 0.5, y: 0.12), CGPoint(x: 0.5, y: 0.88)] {
            var reading = SceneReading()
            reading.ev100 = 9
            reading.scene = .pet
            var center = start
            var settled = false
            for _ in 0..<40 {
                reading.animals = [CGRect(x: center.x - 0.12, y: center.y - 0.072, width: 0.24, height: 0.24)]
                let advice = coach.advise(reading)
                // Turning the camera one way moves the picture the other way.
                switch advice.arrow {
                case .right: center.x -= 0.02
                case .left: center.x += 0.02
                case .down: center.y -= 0.02
                case .up: center.y += 0.02
                default: settled = advice.kind == .good
                }
                if settled { break }
            }
            XCTAssertTrue(settled, "Started at \(start), ended at \(center)")
        }
    }

    func testTinySubjectStepsCloserButViewsDoNot() {
        var reading = SceneReading()
        reading.ev100 = 12
        reading.salient = [CGRect(x: 0.45, y: 0.45, width: 0.1, height: 0.1)]
        XCTAssertEqual(coach.advise(reading).kind, .stepCloser)
        reading.scene = .landscape
        XCTAssertNotEqual(coach.advise(reading).kind, .stepCloser)
    }

    func testLookingDownAtAFaceLowersThePhone() {
        var reading = portrait(face: CGRect(x: 0.40, y: 0.26, width: 0.2, height: 0.2))
        reading.pitch = 40
        XCTAssertEqual(coach.advise(reading).kind, .lowerPhone)
        reading.pitch = -35
        XCTAssertEqual(coach.advise(reading).kind, .raisePhone)
    }

    func testMovingSubjectSilencesFineAdvice() {
        var reading = portrait(face: CGRect(x: 0.4, y: 0.6, width: 0.2, height: 0.2))
        reading.subjectSpeed = 1.2
        XCTAssertEqual(coach.advise(reading).kind, .none)
    }

    func testVeryDark() {
        var reading = SceneReading()
        reading.ev100 = -1
        XCTAssertEqual(coach.advise(reading).kind, .tooDark)
        // Out of amplification: the light reads a little higher, but the picture is still black.
        reading.ev100 = 2
        reading.grid = LumaGrid(columns: 24, rows: 32, uniform: 0.06)
        XCTAssertEqual(coach.advise(reading).kind, .tooDark)
    }

    func testBystanderAndEdgeObjectAreReported() {
        let body = CGRect(x: 0.3, y: 0.2, width: 0.4, height: 0.8)
        var reading = portrait(face: CGRect(x: 0.40, y: 0.26, width: 0.2, height: 0.2), body: body)
        reading.people.append(CGRect(x: 0.02, y: 0.4, width: 0.1, height: 0.3))
        var advice = coach.advise(reading)
        XCTAssertEqual(advice.kind, .distraction)
        XCTAssertEqual(advice.arrow, .right)

        reading.people.removeLast()
        reading.objects = [CGRect(x: 0.9, y: 0.4, width: 0.1, height: 0.2)]
        advice = coach.advise(reading)
        XCTAssertEqual(advice.kind, .distraction)
        XCTAssertEqual(advice.arrow, .left)
    }

    func testBacklitSubject() {
        let columns = 24, rows = 32
        let face = CGRect(x: 0.40, y: 0.26, width: 0.2, height: 0.2)
        let luma = (0..<rows).flatMap { row in
            (0..<columns).map { column -> Double in
                let point = CGPoint(x: (Double(column) + 0.5) / 24, y: (Double(row) + 0.5) / 32)
                return face.contains(point) ? 0.2 : 0.7
            }
        }
        var reading = portrait(face: face)
        reading.grid = LumaGrid(columns: columns, rows: rows, luma: luma, detail: luma.map { _ in 0 })
        XCTAssertEqual(coach.advise(reading).kind, .backlit)
    }

    func testCenteredHorizonMovesToAThird() {
        let columns = 24, rows = 32
        let luma = (0..<rows).flatMap { row in Array(repeating: row < 16 ? 0.8 : 0.3, count: columns) }
        let detail = (0..<rows).flatMap { row in Array(repeating: row < 16 ? 0.001 : 0.03, count: columns) }
        var reading = SceneReading()
        reading.scene = .landscape
        reading.ev100 = 13
        reading.grid = LumaGrid(columns: columns, rows: rows, luma: luma, detail: detail)
        XCTAssertEqual(reading.grid.horizon() ?? 0, 0.5, accuracy: 0.05)
        let advice = coach.advise(reading)
        XCTAssertEqual(advice.kind, .horizonCentered)
        XCTAssertEqual(advice.arrow, .down, "A plain sky should get less room")
    }

    func testSmootherIgnoresFlicker() {
        var smoother = GuidanceSmoother()
        let left = Guidance(kind: .place, title: "Turn left", arrow: .left)
        XCTAssertEqual(smoother.push(left, at: 0).kind, .none)
        XCTAssertEqual(smoother.push(.good, at: 0.2).kind, .none)
        XCTAssertEqual(smoother.push(left, at: 0.3).kind, .none)
        XCTAssertEqual(smoother.push(left, at: 0.8).kind, .place)
        XCTAssertEqual(smoother.push(.good, at: 0.9).kind, .place, "New advice stays long enough to read")
        XCTAssertEqual(smoother.push(.good, at: 2.2).kind, .good)
    }
}

final class AdvisorTests: XCTestCase {
    private let zoom = ZoomAdvisor()

    private func advise(_ reading: SceneReading) -> LensAdvice? {
        zoom.advise(reading, subject: Subject.find(in: reading), ultraWideAvailable: true)
    }

    func testUltraWideForBrightLandscapeOnly() {
        var reading = SceneReading()
        reading.scene = .landscape
        reading.ev100 = 13
        XCTAssertEqual(advise(reading)?.lens, .ultraWide)
        reading.ev100 = 3
        XCTAssertNil(advise(reading), "The 0.5x lens is weak in low light")
    }

    func testUltraWideIsRejectedWhenUnsuitable() {
        var reading = SceneReading()
        reading.zoom = 0.5
        reading.ev100 = 2
        XCTAssertEqual(advise(reading)?.lens, .wide)

        reading.ev100 = 11
        reading.faces = [CGRect(x: 0.4, y: 0.3, width: 0.2, height: 0.2)]
        XCTAssertEqual(advise(reading)?.lens, .wide, "Close faces are stretched at 0.5x")
    }

    func testDigitalZoomIsDiscouraged() {
        var reading = SceneReading()
        reading.zoom = 1.8
        reading.ev100 = 11
        XCTAssertEqual(advise(reading)?.lens, .wide)
    }

    func testNoUltraWideAdviceWithoutTheLens() {
        var reading = SceneReading()
        reading.scene = .landscape
        reading.ev100 = 13
        XCTAssertNil(zoom.advise(reading, subject: nil, ultraWideAvailable: false))
    }

    func testExposureLiftsBacklitFacesAndSettles() {
        let exposure = ExposureAdvisor()
        var reading = SceneReading()
        reading.scene = .portrait
        reading.faces = [CGRect(x: 0.3, y: 0.2, width: 0.4, height: 0.4)]
        // Simulate a camera whose picture brightens with compensation.
        var bias = 0.0
        var changes = 0
        for _ in 0..<20 {
            let luma = ColorMath.encode(min(ColorMath.decode(0.3) * pow(2, bias), 1))
            reading.grid = LumaGrid(columns: 24, rows: 32, uniform: luma)
            guard let next = exposure.nextBias(current: bias, reading: reading, subject: Subject.find(in: reading)) else { break }
            XCTAssertGreaterThan(next, bias)
            bias = next
            changes += 1
        }
        XCTAssertGreaterThan(bias, 0.4)
        XCTAssertLessThan(changes, 20, "Must settle instead of hunting")
        XCTAssertTrue(ExposureAdvisor.limits.contains(bias))
    }

    func testExposureProtectsHighlights() {
        var reading = SceneReading()
        reading.clipped = 0.15
        let next = ExposureAdvisor().nextBias(current: 0, reading: reading, subject: nil)
        XCTAssertLessThan(next ?? 0, 0)
    }

    func testSceneLabels() {
        let face = CGRect(x: 0.4, y: 0.3, width: 0.2, height: 0.2)
        func scene(_ labels: [String: Float], faces: [CGRect] = [], animals: Int = 0, ev: Double? = 10) -> SceneKind {
            SceneKind.classify(labels: labels, faces: faces, people: 0, animals: animals, ev100: ev)
        }
        XCTAssertEqual(scene(["sunset_sunrise": 0.8, "sky": 0.9]), .sunset)
        XCTAssertEqual(scene(["mountain": 0.7]), .landscape)
        XCTAssertEqual(scene(["food": 0.9]), .food)
        XCTAssertEqual(scene(["mountain": 0.7], faces: [face]), .portrait)
        XCTAssertEqual(scene([:], faces: [face, face.offsetBy(dx: 0.25, dy: 0)]), .group)
        XCTAssertEqual(scene([:], ev: 1), .night)
        XCTAssertEqual(scene([:], animals: 1), .pet)
        XCTAssertEqual(scene([:]), .general)
    }
}

final class GeometryTests: XCTestCase {
    func testPreviewMatchesUprightInPortrait() {
        let point = CGPoint(x: 0.2, y: 0.7)
        let shown = FrameOrientation.portrait.previewPoint(fromUpright: point)
        XCTAssertEqual(shown.x, point.x, accuracy: 1e-9)
        XCTAssertEqual(shown.y, point.y, accuracy: 1e-9)
    }

    /// Held with the top edge to the left, the picture's top is along the screen's right side.
    func testLandscapeTopIsScreenRight() {
        let shown = FrameOrientation.landscapeLeft.previewPoint(fromUpright: CGPoint(x: 0.5, y: 0.1))
        XCTAssertEqual(shown.x, 0.9, accuracy: 1e-9)
        XCTAssertEqual(shown.y, 0.5, accuracy: 1e-9)
        XCTAssertEqual(FrameOrientation.landscapeLeft.interfaceRotation, 90)
    }

    func testPreviewAndSensorConversionsAreInverse() {
        let point = CGPoint(x: 0.13, y: 0.81)
        let back = FrameOrientation.previewPoint(fromNative: FrameOrientation.nativePoint(fromPreview: point))
        XCTAssertEqual(back.x, point.x, accuracy: 1e-9)
        XCTAssertEqual(back.y, point.y, accuracy: 1e-9)
    }

    func testCaptureAngles() {
        XCTAssertEqual(FrameOrientation(captureAngle: 0), .landscapeLeft)
        XCTAssertEqual(FrameOrientation(captureAngle: 90), .portrait)
        XCTAssertEqual(FrameOrientation(captureAngle: 180), .landscapeRight)
        XCTAssertEqual(FrameOrientation(captureAngle: 270), .upsideDown)
        XCTAssertEqual(FrameOrientation(captureAngle: 360), .landscapeLeft)
    }

    func testGravity() {
        XCTAssertEqual(MotionSample(gravityX: 0, y: -1, z: 0, rotationRate: 0).rollFromLevel, 0, accuracy: 1e-6)
        // Leaning clockwise by 10 degrees.
        let leaning = MotionSample(gravityX: sin(.pi / 18), y: -cos(.pi / 18), z: 0, rotationRate: 0)
        XCTAssertEqual(leaning.rollFromLevel, 10, accuracy: 1e-6)
        // Landscape with the top edge to the left is level too.
        XCTAssertEqual(MotionSample(gravityX: -1, y: 0, z: 0, rotationRate: 0).rollFromLevel, 0, accuracy: 1e-6)
        // Lying on a table with the screen up, the camera looks straight down.
        XCTAssertEqual(MotionSample(gravityX: 0, y: 0, z: -1, rotationRate: 0).pitch, 90, accuracy: 1e-6)
    }

    func testGridRotation() {
        // In portrait, the sensor's left edge is the top of the picture.
        let columns = 4, rows = 3
        let luma = (0..<rows).flatMap { _ in [0.9, 0.5, 0.5, 0.1] }
        let grid = LumaGrid(columns: columns, rows: rows, luma: luma, detail: luma.map { _ in 0 })
        let upright = grid.upright(for: .portrait)
        XCTAssertEqual(upright.columns, 3)
        XCTAssertEqual(upright.rows, 4)
        XCTAssertEqual(Array(upright.luma.prefix(3)), [0.9, 0.9, 0.9])
        XCTAssertEqual(Array(upright.luma.suffix(3)), [0.1, 0.1, 0.1])
    }
}
