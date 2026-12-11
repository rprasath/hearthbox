import AppKit
import AVFoundation
import OrganizerCore
import Photos
import Vision

/// iCloud relief's PhotoKit side. Reading uses only what is on this Mac (no downloads). Archive,
/// album, delete and lighter copies change things and run only on the user's click; Apple shows its
/// own confirmation before anything is deleted.
enum ApplePhotosRelief {
    /// A test copy of the app (started with its own data folder) never writes to the real Photos library.
    static var writesAllowed: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["HEARTHBOX_DATA_DIR"] == nil || env["HEARTHBOX_ALLOW_PHOTOS_WRITES"] == "1"
    }

    static func asset(_ id: String) -> PHAsset? { PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject }

    static func original(of a: PHAsset) -> PHAssetResource? {
        let r = PHAssetResource.assetResources(for: a)
        return r.first { $0.type == .photo || $0.type == .video } ?? r.first
    }

    static func size(of r: PHAssetResource) -> Int64 {
        guard r.responds(to: NSSelectorFromString("fileSize")) else { return 0 }
        return (r.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
    }

    /// Every photo and video as relief facts. Sizes and names come from the cache, else from
    /// PhotoKit's resource records (stored for next time, at most `lookUp` per call).
    static func assets(store: ReliefFactsStore, hashes: [String: UInt64], lookUp: Int = 4000) -> [ReliefAsset] {
        let cached = (try? store.all()) ?? [:]
        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        options.includeAssetSourceTypes = [.typeUserLibrary]
        let result = PHAsset.fetchAssets(with: options)
        var out: [ReliefAsset] = []
        var looked = 0
        result.enumerateObjects { a, _, _ in
            guard a.mediaType == .image || a.mediaType == .video else { return }
            var size = cached[a.localIdentifier]?.size, name = cached[a.localIdentifier]?.filename
            if size == nil, looked < lookUp, let r = original(of: a) {
                looked += 1
                size = Self.size(of: r); name = r.originalFilename
                try? store.setResource(a.localIdentifier, size: size ?? 0, filename: name ?? "")
            }
            out.append(ReliefAsset(id: a.localIdentifier, created: a.creationDate, isVideo: a.mediaType == .video, size: size ?? 0,
                                   duration: a.duration, pixelWidth: a.pixelWidth, pixelHeight: a.pixelHeight, favorite: a.isFavorite,
                                   filename: name ?? "", isScreenshot: a.mediaSubtypes.contains(.photoScreenshot),
                                   isScreenRecording: a.mediaSubtypes.contains(.videoScreenRecording),
                                   burstID: a.representsBurst || a.burstIdentifier != nil ? a.burstIdentifier : nil,
                                   hasLocation: a.location != nil, perceptualHash: hashes[a.localIdentifier],
                                   analysis: cached[a.localIdentifier]?.analysis))
        }
        return out
    }

    /// Analyzes up to `limit` photos that have none yet, from their local thumbnails.
    static func analyze(_ ids: [String], store: ReliefFactsStore, family: [VNFeaturePrintObservation]?, limit: Int) -> Int {
        var done = 0
        for id in ids.prefix(limit) {
            guard let a = asset(id) else { continue }
            var image: CGImage?
            let o = PHImageRequestOptions()
            o.isNetworkAccessAllowed = false
            o.isSynchronous = true
            o.deliveryMode = .highQualityFormat
            o.resizeMode = .fast
            PHImageManager.default().requestImage(for: a, targetSize: CGSize(width: 1024, height: 1024), contentMode: .aspectFit, options: o) { img, _ in
                image = img?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            }
            // No local thumbnail: recorded as analyzed with nothing found.
            let result = image.map { ReliefVision.analyze($0, family: family) } ?? ReliefAnalysis()
            try? store.setAnalysis(id, result)
            done += 1
        }
        return done
    }
}

/// The real Photos library, for archive and removal.
struct PhotoKitWriter: PhotoLibraryWriting {
    enum Refused: LocalizedError {
        case testCopy, notFound, noAccess
        var errorDescription: String? {
            switch self {
            case .testCopy: "This test copy of Hearthbox does not change the Photos library."
            case .notFound: "The item is no longer in Photos."
            case .noAccess: "Hearthbox needs permission to change Photos (System Settings > Privacy & Security > Photos)."
            }
        }
    }

    func check() throws {
        guard ApplePhotosRelief.writesAllowed else { throw Refused.testCopy }
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { throw Refused.noAccess }
    }

    func exportOriginals(_ id: String, to dir: URL) async throws -> [URL] {
        try check()
        guard let a = ApplePhotosRelief.asset(id) else { throw Refused.notFound }
        let resources = PHAssetResource.assetResources(for: a)
        let wanted: [PHAssetResourceType] = [.photo, .video, .pairedVideo, .fullSizePhoto, .fullSizeVideo, .fullSizePairedVideo]
        var out: [URL] = []
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true   // the user chose to archive: download the original from iCloud
        for r in resources where wanted.contains(r.type) {
            var name = r.originalFilename
            if [.fullSizePhoto, .fullSizeVideo, .fullSizePairedVideo].contains(r.type) {
                name = ((name as NSString).deletingPathExtension) + " (edited)." + (name as NSString).pathExtension
            }
            let url = dir.appendingPathComponent(FileMover.freePath(dir.appendingPathComponent(name).path).components(separatedBy: "/").last!)
            try await PHAssetResourceManager.default().writeData(for: r, toFile: url, options: options)
            out.append(url)
        }
        return out
    }

    func info(_ id: String) -> ArchiveSidecar? {
        guard let a = ApplePhotosRelief.asset(id) else { return nil }
        var albums: [String] = []
        PHAssetCollection.fetchAssetCollectionsContaining(a, with: .album, options: nil).enumerateObjects { c, _, _ in
            if let t = c.localizedTitle { albums.append(t) }
        }
        return ArchiveSidecar(originalFilename: ApplePhotosRelief.original(of: a)?.originalFilename ?? id, date: a.creationDate,
                              latitude: a.location?.coordinate.latitude, longitude: a.location?.coordinate.longitude,
                              favorite: a.isFavorite, albums: albums, photosID: id)
    }

    func addToAlbum(_ ids: [String], named: String) async throws {
        try check()
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        let find = PHFetchOptions()
        find.predicate = NSPredicate(format: "title = %@", named)
        let existing = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: find).firstObject
        try await PHPhotoLibrary.shared().performChanges {
            let request = existing.flatMap { PHAssetCollectionChangeRequest(for: $0) }
                ?? PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: named)
            request.addAssets(assets)
        }
    }

    func delete(_ ids: [String]) async throws -> Bool {
        try check()
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        do {
            // Photos shows its own "Delete N items?" confirmation.
            try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.deleteAssets(assets) }
            return true
        } catch let e as NSError where e.domain == PHPhotosErrorDomain && e.code == PHPhotosError.userCancelled.rawValue {
            return false
        } catch let e as NSError where e.code == 3072 {   // NSUserCancelledError
            return false
        }
    }

    func createVideo(from url: URL, like original: String) async throws -> String {
        try check()
        let o = ApplePhotosRelief.asset(original)
        var newID = ""
        try await PHPhotoLibrary.shared().performChanges {
            guard let r = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url) else { return }
            r.creationDate = o?.creationDate
            r.location = o?.location
            r.isFavorite = o?.isFavorite ?? false
            newID = r.placeholderForCreatedAsset?.localIdentifier ?? ""
        }
        return newID
    }

    /// 1080p HEVC.
    static func transcode(_ src: URL, _ dst: URL) async throws {
        let asset = AVURLAsset(url: src)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHEVC1920x1080) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try await session.export(to: dst, as: .mov)
    }
}
