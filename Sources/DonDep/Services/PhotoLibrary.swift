import AppKit
import Foundation
import os
import Photos

/// An image or video in the Photos library, as the duplicate finder sees it.
struct PhotoAsset: Identifiable, Hashable, Sendable {
    enum Media: Sendable { case image, video }

    /// Photos' local identifier.
    let id: String
    let media: Media
    /// The original file name, as imported.
    let name: String
    /// Nil when Photos has no date for it, so an unknown date never looks like the original.
    let created: Date?
    /// Changes with every edit, favourite or album change; compared again right before removal.
    let modified: Date?
    var isFavorite = false
    var isHidden = false
    /// Edited in Photos: the edits live with this asset only.
    var isEdited = false
    /// In at least one of your albums.
    var isInAlbum = false
    /// False for what Photos won't delete, such as photos synced from a computer.
    var canDelete = true
    /// Bytes of the original resources (the photo or video as imported, and a Live Photo's video); nil when Photos
    /// doesn't say.
    var size: Int64? = nil

    static func == (lhs: PhotoAsset, rhs: PhotoAsset) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// What macOS lets CLMM do with the Photos library.
enum PhotoAccess: Sendable, Equatable {
    /// Never asked: CLMM asks only when you scan the library.
    case notDetermined
    case denied, restricted
    /// Only the photos you picked.
    case limited
    case authorized

    var canRead: Bool { self == .limited || self == .authorized }
}

/// How reading an asset's originals ended.
enum PhotoRead: Sendable, Equatable {
    case done
    /// An original is only in iCloud, and reading it would download it.
    case notLocal
    case failed
    case cancelled
}

/// Everything the Photos duplicate finder and its screen need from a photo library, so tests and previews use a fake
/// one and never touch the real library.
protocol PhotoLibrary: Sendable {
    /// Reads the current state without asking.
    var access: PhotoAccess { get }
    /// Asks macOS for read and write access; the prompt shows only the first time.
    func requestAccess() async -> PhotoAccess
    /// Every image and video, hidden ones too, never those in Recently Deleted.
    func assets() -> [PhotoAsset]
    /// Hands the data of each original resource of an asset to `consume`, tagged by resource, in a fixed order, never
    /// downloading anything.
    func readOriginals(of id: String, isCancelled: @escaping @Sendable () -> Bool,
                       consume: @escaping @Sendable (_ resource: Int, _ data: Data) -> Void) -> PhotoRead
    /// The assets with these identifiers as they are now; one that is missing was deleted or is in Recently Deleted.
    func current(_ ids: [String]) -> [PhotoAsset]
    /// Asks Photos to delete these assets. Photos confirms with the user and moves them to Recently Deleted.
    func delete(_ ids: [String]) async throws
    /// A thumbnail from what is on this Mac, never downloaded.
    @MainActor func thumbnail(of id: String, side: CGFloat) async -> NSImage?
}

/// The real Photos library, through PhotoKit, with network access always off.
struct SystemPhotoLibrary: PhotoLibrary {
    static let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!

    /// Original resources, compared in this order; edits (full-size renders, adjustment data) are left out.
    private static let originalTypes: [PHAssetResourceType] = [.photo, .video, .audio, .alternatePhoto, .pairedVideo]
    private static let editTypes: Set<PHAssetResourceType> = [.fullSizePhoto, .fullSizeVideo, .adjustmentData, .fullSizePairedVideo]

    var access: PhotoAccess { Self.access(PHPhotoLibrary.authorizationStatus(for: .readWrite)) }

    func requestAccess() async -> PhotoAccess {
        // Outside an app bundle there is no usage description, and macOS would end the process instead of asking.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return access }
        return Self.access(await PHPhotoLibrary.requestAuthorization(for: .readWrite))
    }

    private static func access(_ status: PHAuthorizationStatus) -> PhotoAccess {
        switch status {
        case .authorized: .authorized
        case .limited: .limited
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .notDetermined
        @unknown default: .denied
        }
    }

    private static var fetchOptions: PHFetchOptions {
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        options.includeAllBurstAssets = true
        options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        return options
    }

    func assets() -> [PhotoAsset] {
        guard access.canRead else { return [] }
        let inAlbums = Self.assetsInAlbums()
        var found: [PhotoAsset] = []
        PHAsset.fetchAssets(with: Self.fetchOptions).enumerateObjects { asset, _, _ in
            found.append(Self.photoAsset(asset, isInAlbum: inAlbums.contains(asset.localIdentifier)))
        }
        return found
    }

    func current(_ ids: [String]) -> [PhotoAsset] {
        guard access.canRead, !ids.isEmpty else { return [] }
        var found: [PhotoAsset] = []
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: Self.fetchOptions).enumerateObjects { asset, _, _ in
            let albums = PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil)
            found.append(Self.photoAsset(asset, isInAlbum: albums.count > 0))
        }
        return found
    }

    /// Identifiers of every asset in one of your albums, read album by album rather than asking for each asset.
    private static func assetsInAlbums() -> Set<String> {
        var ids = Set<String>()
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil).enumerateObjects { album, _, _ in
            PHAsset.fetchAssets(in: album, options: fetchOptions).enumerateObjects { asset, _, _ in ids.insert(asset.localIdentifier) }
        }
        return ids
    }

    private static func photoAsset(_ asset: PHAsset, isInAlbum: Bool) -> PhotoAsset {
        let resources = PHAssetResource.assetResources(for: asset)
        let originals = originals(resources)
        // `fileSize` is not public API, so it is read only where it exists; without it, sizes come from reading.
        let sizes = originals.map { resource -> Int64? in
            guard resource.responds(to: NSSelectorFromString("fileSize")) else { return nil }
            return (resource.value(forKey: "fileSize") as? NSNumber)?.int64Value
        }
        let size: Int64? = sizes.contains(nil) || originals.isEmpty ? nil : sizes.reduce(0) { $0 + ($1 ?? 0) }
        return PhotoAsset(id: asset.localIdentifier, media: asset.mediaType == .video ? .video : .image,
                          name: originals.first?.originalFilename ?? resources.first?.originalFilename ?? "",
                          created: asset.creationDate, modified: asset.modificationDate, isFavorite: asset.isFavorite,
                          isHidden: asset.isHidden, isEdited: resources.contains { editTypes.contains($0.type) },
                          isInAlbum: isInAlbum, canDelete: asset.canPerform(.delete), size: size)
    }

    private static func originals(_ resources: [PHAssetResource]) -> [PHAssetResource] {
        originalTypes.compactMap { type in resources.first { $0.type == type } }
    }

    func readOriginals(of id: String, isCancelled: @escaping @Sendable () -> Bool,
                       consume: @escaping @Sendable (_ resource: Int, _ data: Data) -> Void) -> PhotoRead {
        guard access.canRead, let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: Self.fetchOptions).firstObject else {
            return .failed
        }
        let originals = Self.originals(PHAssetResource.assetResources(for: asset))
        guard !originals.isEmpty else { return .failed }
        let manager = PHAssetResourceManager.default()
        for resource in originals {
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = false
            let tag = resource.type.rawValue
            let finished = DispatchSemaphore(value: 0)
            let failure = OSAllocatedUnfairLock<NSError?>(initialState: nil)
            let request = manager.requestData(for: resource, options: options) { data in
                consume(tag, data)
            } completionHandler: { error in
                failure.withLock { $0 = error as NSError? }
                finished.signal()
            }
            var cancelled = false
            while finished.wait(timeout: .now() + .milliseconds(200)) == .timedOut {
                if !cancelled, isCancelled() {
                    manager.cancelDataRequest(request)
                    cancelled = true
                }
            }
            if cancelled || isCancelled() { return .cancelled }
            if let error = failure.withLock({ $0 }) {
                return error.domain == PHPhotosErrorDomain && error.code == PHPhotosError.Code.networkAccessRequired.rawValue ? .notLocal : .failed
            }
        }
        return .done
    }

    func delete(_ ids: [String]) async throws {
        guard !ids.isEmpty else { return }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(PHAsset.fetchAssets(withLocalIdentifiers: ids, options: Self.fetchOptions))
        }
    }

    @MainActor
    func thumbnail(of id: String, side: CGFloat) async -> NSImage? {
        guard access.canRead, let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: Self.fetchOptions).firstObject else {
            return nil
        }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = false
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let size = CGSize(width: side * scale, height: side * scale)
        return await withCheckedContinuation { continuation in
            let once = OSAllocatedUnfairLock(initialState: false)
            PHImageManager.default().requestImage(for: asset, targetSize: size, contentMode: .aspectFill, options: options) { image, _ in
                guard once.withLock({ done in defer { done = true }; return !done }) else { return }
                continuation.resume(returning: image)
            }
        }
    }
}
