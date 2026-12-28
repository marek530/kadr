import CoreGraphics
import Foundation
import ImageIO

/// One press of the shutter: an untouched original plus the latest enhanced version.
struct Shot: Codable, Identifiable, Equatable, Sendable {
    enum Status: String, Codable, Sendable { case enhancing, ready, failed }

    let id: UUID
    let date: Date
    let originalExtension: String
    var scene: SceneKind
    var style: EditStyle = .natural
    var status: Status = .enhancing
    var changes: [String] = []
    /// File name of the current enhanced version. Changes on every redo.
    var enhancedName: String?
    var originalInPhotos = false
    var stylesInPhotos: Set<EditStyle> = []

    var isCurrentStyleInPhotos: Bool { stylesInPhotos.contains(style) }
}

/// Keeps shots in the app's own folder. Originals are written once and never opened for writing again.
@MainActor
final class ShotStore: ObservableObject {
    @Published private(set) var shots: [Shot] = []

    let folder: URL

    nonisolated static var defaultFolder: URL {
        URL.applicationSupportDirectory.appending(path: "Shots", directoryHint: .isDirectory)
    }

    init(folder: URL = ShotStore.defaultFolder) {
        self.folder = folder
        load()
    }

    func shot(_ id: Shot.ID) -> Shot? { shots.first { $0.id == id } }

    func originalURL(_ shot: Shot) -> URL {
        directory(shot.id).appending(path: "original.\(shot.originalExtension)")
    }

    func enhancedURL(_ shot: Shot) -> URL? {
        shot.enhancedName.map { directory(shot.id).appending(path: $0) }
    }

    func add(original: Data, scene: SceneKind, date: Date = .now) throws -> Shot {
        let shot = Shot(id: UUID(), date: date, originalExtension: Self.fileExtension(of: original), scene: scene)
        try FileManager.default.createDirectory(at: directory(shot.id), withIntermediateDirectories: true)
        try original.write(to: originalURL(shot), options: .withoutOverwriting)
        try save(shot)
        shots.insert(shot, at: 0)
        return shot
    }

    func setEnhanced(_ result: EditResult, style: EditStyle, for id: Shot.ID) throws {
        guard var shot = shot(id) else { return }
        let old = enhancedURL(shot)
        let name = "enhanced-\(style.rawValue)-\(UUID().uuidString.prefix(8)).\(result.fileExtension)"
        try result.data.write(to: directory(id).appending(path: name), options: .atomic)
        shot.enhancedName = name
        shot.style = style
        shot.scene = result.scene
        shot.changes = result.recipe.changes
        shot.status = .ready
        try save(shot)
        replace(shot)
        if let old { try? FileManager.default.removeItem(at: old) }
    }

    func update(_ id: Shot.ID, _ change: (inout Shot) -> Void) {
        guard var shot = shot(id) else { return }
        change(&shot)
        try? save(shot)
        replace(shot)
    }

    /// Removes the app's copies. Photos already saved to the Photos library stay there.
    func delete(_ id: Shot.ID) {
        try? FileManager.default.removeItem(at: directory(id))
        shots.removeAll { $0.id == id }
    }

    // MARK: Files

    private func directory(_ id: Shot.ID) -> URL {
        folder.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    private func save(_ shot: Shot) throws {
        try JSONEncoder().encode(shot).write(to: directory(shot.id).appending(path: "shot.json"), options: .atomic)
    }

    private func replace(_ shot: Shot) {
        if let index = shots.firstIndex(where: { $0.id == shot.id }) { shots[index] = shot }
    }

    private func load() {
        let folders = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        shots = folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appending(path: "shot.json")),
                  var shot = try? JSONDecoder().decode(Shot.self, from: data)
            else { return nil }
            // The app was closed mid-edit. The original is safe, so offer to try again.
            if shot.status == .enhancing { shot.status = shot.enhancedName == nil ? .failed : .ready }
            return shot
        }
        .sorted { $0.date > $1.date }
    }

    private static func fileExtension(of data: Data) -> String {
        data.starts(with: [0xFF, 0xD8]) ? "jpg" : "heic"
    }
}

enum ImageLoader {
    /// Decodes at screen size instead of loading twelve megapixels to show a thumbnail.
    static func image(at url: URL, longSide: CGFloat) async -> CGImage? {
        await Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: longSide
            ] as CFDictionary)
        }.value
    }
}
