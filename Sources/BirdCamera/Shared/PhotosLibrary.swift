import BirdCameraCore
import Foundation
import Photos

/// Adds pictures to Photos. The app may only add: it can't see what's already in the library.
enum PhotosLibrary {
    struct Refused: LocalizedError {
        #if os(macOS)
        var errorDescription: String? { "Bird Camera can't add to Photos yet. Allow it in System Settings → Privacy & Security → Photos." }
        #else
        var errorDescription: String? { "Bird Camera can't add to Photos yet. Allow it in Settings → Privacy & Security → Photos." }
        #endif
    }

    static func add(_ pictures: [BirdPicture]) async throws {
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else { throw Refused() }
        try await PHPhotoLibrary.shared().performChanges {
            for picture in pictures {
                guard let file = picture.file else { continue }
                let request = PHAssetCreationRequest.forAsset()
                request.creationDate = picture.date  // the camera writes no date inside its files
                request.addResource(with: picture.isVideo ? .video : .photo, fileURL: file, options: nil)
            }
        }
    }
}
