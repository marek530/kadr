import SwiftUI
import XCTest
@testable import Kadr

@MainActor
final class StoreTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testOriginalSurvivesEveryRedo() async throws {
        let original = try Samples.data("coffee")
        let store = ShotStore(folder: folder)
        let shot = try store.add(original: original, scene: .food)
        let engine = EditEngine()
        var files: Set<URL> = []
        for style in EditStyle.allCases {
            let result = try await engine.enhance(original, style: style, sceneHint: nil, allowsBackgroundBlur: true)
            try store.setEnhanced(result, style: style, for: shot.id)
            let current = try XCTUnwrap(store.shot(shot.id))
            XCTAssertEqual(current.style, style)
            XCTAssertEqual(current.status, .ready)
            files.insert(try XCTUnwrap(store.enhancedURL(current)))
            XCTAssertEqual(try Data(contentsOf: store.originalURL(current)), original)
        }
        XCTAssertEqual(files.count, EditStyle.allCases.count)
        XCTAssertEqual(files.filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }.count, 1)
    }

    func testShotsComeBackAfterRestart() throws {
        let first = ShotStore(folder: folder)
        let shot = try first.add(original: Samples.data("cat"), scene: .pet)
        let second = ShotStore(folder: folder)
        XCTAssertEqual(second.shots.map(\.id), [shot.id])
        XCTAssertEqual(second.shots.first?.status, .failed, "An interrupted edit is offered again")
        second.delete(shot.id)
        XCTAssertTrue(ShotStore(folder: folder).shots.isEmpty)
    }
}

/// Draws the real screens with fixed state so their layout can be looked at.
@MainActor
final class ScreenTests: XCTestCase {
    private func snapshot<V: View>(_ view: V, as name: String) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        try await Task.sleep(for: .seconds(1.5))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let data = try XCTUnwrap(image.pngData())
        Samples.keep(data, as: "screen-\(name).png")
        XCTAssertGreaterThan(data.count, 5_000)
        window.isHidden = true
    }

    private func makeStore() -> ShotStore {
        ShotStore(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    }

    func testCameraScreens() async throws {
        let states: [(String, Guidance, FrameOrientation, LensAdvice?)] = [
            ("place", Guidance(kind: .place, title: "Turn right", detail: "Line up the dot with the ring", arrow: .right,
                               subject: CGPoint(x: 0.12, y: 0.4), target: CGPoint(x: 1.0 / 3, y: 0.36)), .portrait, nil),
            ("good", .good, .portrait, nil),
            ("closer", Guidance(kind: .stepCloser, title: "Step closer", detail: "The subject is small", arrow: .closer,
                                highlight: CGRect(x: 0.4, y: 0.5, width: 0.16, height: 0.12)), .portrait,
             LensAdvice(lens: .ultraWide, reason: "Takes in the whole view")),
            ("landscape", Guidance(kind: .horizonCentered, title: "Tilt down", detail: "Show more foreground", arrow: .down,
                                   subject: CGPoint(x: 0.5, y: 0.5), target: CGPoint(x: 0.5, y: 1.0 / 3)), .landscapeLeft, nil)
        ]
        for (name, guidance, orientation, lens) in states {
            let settings = AppSettings()
            let store = makeStore()
            let model = CameraModel(settings: settings, store: store)
            model.facts = CameraFacts(hasUltraWide: true, hasFlash: true, minimumZoom: 0.5)
            // The simulator has no camera, so the screen is asked for its running state directly.
            let screen = CameraScreen(startsCamera: false)
                .environmentObject(settings).environmentObject(store).environmentObject(model)
            model.access = .ready
            model.guidance = guidance
            model.orientation = orientation
            model.lensAdvice = lens
            try await snapshot(screen, as: "camera-\(name)")
        }
    }

    func testReviewAndSettings() async throws {
        let settings = AppSettings()
        let store = makeStore()
        let model = CameraModel(settings: settings, store: store)
        for name in ["cat", "china_under"] {
            let original = try Samples.data(name)
            let shot = try store.add(original: original, scene: .general)
            let result = try await EditEngine().enhance(original, style: .natural, sceneHint: nil, allowsBackgroundBlur: true)
            try store.setEnhanced(result, style: .natural, for: shot.id)
        }
        try await snapshot(
            ReviewScreen().environmentObject(settings).environmentObject(store).environmentObject(model), as: "review"
        )
        try await snapshot(
            SettingsScreen().environmentObject(settings).environmentObject(model), as: "settings"
        )
    }

    func testCameraFailureIsExplained() async throws {
        let settings = AppSettings()
        let store = makeStore()
        let model = CameraModel(settings: settings, store: store)
        model.access = .denied
        try await snapshot(
            CameraScreen(startsCamera: false).environmentObject(settings).environmentObject(store).environmentObject(model),
            as: "camera-denied"
        )
    }
}
