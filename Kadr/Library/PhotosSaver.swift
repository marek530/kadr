import Foundation
import Photos

enum PhotosError: LocalizedError {
    case denied

    var errorDescription: String? {
        "Kadr isn't allowed to add photos. Turn it on in Settings > Privacy & Security > Photos."
    }
}

/// Adds files to the Photos library. The app asks only for permission to add, so it can't see other photos.
enum PhotosSaver {
    static func save(_ file: URL, name: String, date: Date) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw PhotosError.denied }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = name
            options.shouldMoveFile = false
            request.addResource(with: .photo, fileURL: file, options: options)
            request.creationDate = date
        }
    }
}
