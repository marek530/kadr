import SwiftUI

@main
struct KadrApp: App {
    @StateObject private var settings: AppSettings
    @StateObject private var store: ShotStore
    @StateObject private var model: CameraModel

    init() {
        let settings = AppSettings()
        let store = ShotStore()
        _settings = StateObject(wrappedValue: settings)
        _store = StateObject(wrappedValue: store)
        _model = StateObject(wrappedValue: CameraModel(settings: settings, store: store))
    }

    var body: some Scene {
        WindowGroup {
            if Self.isRunningTests {
                Color.black
            } else {
                CameraScreen()
                    .environmentObject(settings)
                    .environmentObject(store)
                    .environmentObject(model)
                    .preferredColorScheme(.dark)
            }
        }
    }

    /// Unit tests load inside the app. They must not trigger the camera permission prompt.
    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}
