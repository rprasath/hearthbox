import AppKit
import OrganizerCore
import Photos

/// Read-only access to the Apple Photos library through PhotoKit. Hearthbox never changes the
/// library (no change requests anywhere) and never downloads originals from iCloud: every image
/// request has network access off, so only what is already on this Mac is used.
enum ApplePhotosLibrary {
    enum Access: Equatable { case notAsked, allowed, limited, denied }

    static var access: Access {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .notDetermined: .notAsked
        case .authorized: .allowed
        case .limited: .limited
        default: .denied
        }
    }

    /// Shows the macOS prompt the first time; afterwards returns the answer the user gave.
    static func requestAccess() async -> Access {
        guard access == .notAsked else { return access }
        _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return access
    }

    static var privacySettingsURL: URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!
    }

    /// Every photo and video, as plain facts. Runs off the main thread.
    static func fetchAssets() -> [ApplePhotoAsset] {
        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        options.includeAssetSourceTypes = [.typeUserLibrary, .typeCloudShared, .typeiTunesSynced]
        let result = PHAsset.fetchAssets(with: options)
        var out: [ApplePhotoAsset] = []
        out.reserveCapacity(result.count)
        result.enumerateObjects { a, _, _ in
            guard a.mediaType == .image || a.mediaType == .video else { return }
            out.append(ApplePhotoAsset(id: a.localIdentifier, created: a.creationDate,
                                       latitude: a.location?.coordinate.latitude, longitude: a.location?.coordinate.longitude,
                                       isVideo: a.mediaType == .video, favorite: a.isFavorite,
                                       pixelWidth: a.pixelWidth, pixelHeight: a.pixelHeight, size: 0, duration: a.duration))
        }
        return out
    }

    /// The original's size in bytes, from PhotoKit's resource record (no download).
    static func originalSize(of id: String) -> Int64 {
        guard let a = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return 0 }
        let resources = PHAssetResource.assetResources(for: a)
        let original = resources.first { $0.type == .photo || $0.type == .video || $0.type == .fullSizePhoto } ?? resources.first
        guard let r = original, r.responds(to: NSSelectorFromString("fileSize")) else { return 0 }
        return (r.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
    }

    static func imageOptions(synchronous: Bool) -> PHImageRequestOptions {
        let o = PHImageRequestOptions()
        o.isNetworkAccessAllowed = false  // never download from iCloud
        o.isSynchronous = synchronous
        o.deliveryMode = synchronous ? .highQualityFormat : .opportunistic
        o.resizeMode = .fast
        o.version = .current
        return o
    }

    /// Perceptual hash of the local thumbnail (nil when Photos has none on this Mac). Synchronous.
    static func thumbnailHash(of id: String) -> UInt64? {
        guard let a = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        var hash: UInt64?
        PHImageManager.default().requestImage(for: a, targetSize: CGSize(width: 128, height: 128), contentMode: .aspectFit,
                                              options: imageOptions(synchronous: true)) { image, _ in
            if let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) { hash = PerceptualHash.dHash(of: cg) }
        }
        return hash
    }

    /// A thumbnail for the grid; `done` may be called twice (a quick one, then a sharper one).
    @discardableResult
    static func thumbnail(_ id: String, size: CGFloat, done: @escaping @MainActor (NSImage?) -> Void) -> PHImageRequestID? {
        guard let a = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else {
            Task { @MainActor in done(nil) }
            return nil
        }
        return PHImageManager.default().requestImage(for: a, targetSize: CGSize(width: size * 2, height: size * 2), contentMode: .aspectFill,
                                                     options: imageOptions(synchronous: false)) { image, _ in
            Task { @MainActor in done(image) }
        }
    }

    static func cancel(_ request: PHImageRequestID) { PHImageManager.default().cancelImageRequest(request) }

    /// Shows the item in the Photos app (asks macOS once for permission to control Photos).
    static func openInPhotos(_ id: String) {
        let escaped = id.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let source = """
            tell application "Photos"
                activate
                try
                    spotlight media item id "\(escaped)"
                end try
            end tell
            """
        DispatchQueue.global(qos: .userInitiated).async {
            var error: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&error)
            if error != nil {
                DispatchQueue.main.async {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Photos.app"))
                }
            }
        }
    }
}
