import Photos
import UniformTypeIdentifiers

/// Saves photos and videos into a "Photobooth" album in the Photos app. With only add-only
/// access (no album management) the item still goes into the library, just not the album.
enum PhotoLibrary {
    static let albumName = "SnapSpot Booth"

    @discardableResult
    static func save(photo data: Data) async throws -> String? {
        let id = try await save { $0.addResource(with: .photo, data: data, options: nil) }
        if let id { PhotoLibraryIndex.shared.record(key: PhotoLibraryIndex.digest(data), assetID: id) }
        return id
    }

    /// An animated GIF (Photos keeps it animated when the resource is typed as GIF).
    @discardableResult
    static func save(gif data: Data) async throws -> String? {
        let id = try await save {
            let options = PHAssetResourceCreationOptions()
            options.uniformTypeIdentifier = UTType.gif.identifier
            $0.addResource(with: .photo, data: data, options: options)
        }
        if let id { PhotoLibraryIndex.shared.record(key: PhotoLibraryIndex.digest(data), assetID: id) }
        return id
    }

    @discardableResult
    static func save(videoAt url: URL) async throws -> String? {
        let id = try await save { $0.addResource(with: .video, fileURL: url, options: nil) }
        if let id { PhotoLibraryIndex.shared.record(key: PhotoLibraryIndex.fileKey(url), assetID: id) }
        return id
    }

    /// Returns the new asset's local identifier (nil if Photos didn't report one). In a test sandbox
    /// nothing reaches the Photo Library: the item goes to the in-memory library (`PreviewPhotosLibrary`)
    /// under a `sandbox/` id, so Delete everywhere still finds and removes it there.
    private static func save(_ addResource: @escaping (PHAssetCreationRequest) -> Void) async throws -> String? {
        if KioskLaunch.storage.isSandbox { return await saveToSandbox() }
        let created = CreatedAsset()
        if await PHPhotoLibrary.requestAuthorization(for: .readWrite) == .authorized {
            let album = try await findOrCreateAlbum()
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                addResource(request)
                created.id = request.placeholderForCreatedAsset?.localIdentifier
                if let album, let placeholder = request.placeholderForCreatedAsset {
                    PHAssetCollectionChangeRequest(for: album)?.addAssets([placeholder] as NSArray)
                }
            }
            return created.id
        }
        let addOnly = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard addOnly == .authorized || addOnly == .limited else {
            throw PTPError(description: "Photos access denied. Allow it in Settings > Privacy & Security > Photos.")
        }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            addResource(request)
            created.id = request.placeholderForCreatedAsset?.localIdentifier
        }
        return created.id
    }

    static let sandboxIDPrefix = "sandbox/"

    @MainActor
    private static func saveToSandbox() -> String {
        let id = sandboxIDPrefix + UUID().uuidString
        PreviewPhotosLibrary.shared.library.append(id)
        SandboxLog.append("Photos: test sandbox, not saved to the Photo Library (\(id))")
        return id
    }

    private final class CreatedAsset: @unchecked Sendable { var id: String? }

    private static func findOrCreateAlbum() async throws -> PHAssetCollection? {
        func fetch() -> PHAssetCollection? {
            let options = PHFetchOptions()
            options.predicate = NSPredicate(format: "title == %@", albumName)
            return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: options).firstObject
        }
        if let album = fetch() { return album }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: albumName)
        }
        return fetch()
    }
}
