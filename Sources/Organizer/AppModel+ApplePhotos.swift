import AppKit
import OrganizerCore
import Photos

/// The Apple Photos library as a second, read-only source (opt-in).
extension AppModel {
    /// Turns the Photos library on (asking macOS for access) or off (forgetting what was indexed).
    func setIncludeApplePhotos(_ on: Bool) {
        config.includeApplePhotos = on
        saveConfig()
        if on {
            Task {
                let access = await ApplePhotosLibrary.requestAccess()
                applePhotosAccess = access
                if access == .denied {
                    lastMessage = "macOS didn't give Hearthbox access to Photos. Allow it in System Settings > Privacy & Security > Photos."
                }
                syncApplePhotos()
            }
        } else {
            applePhotosTask?.cancel()
            applePhotosTask = nil
            try? ApplePhotosStore(index: index).removeAll()
            applePhotos = []
            alreadyInPhotos = []
            if let o = applePhotosObserver { PHPhotoLibrary.shared().unregisterChangeObserver(o); applePhotosObserver = nil }
        }
    }

    /// Reads the Photos library's list of assets, then hashes local thumbnails in the background.
    /// Never downloads from iCloud and never changes the library.
    func syncApplePhotos() {
        applePhotosAccess = ApplePhotosLibrary.access
        guard config.includeApplePhotos, applePhotosAccess == .allowed || applePhotosAccess == .limited else {
            applePhotos = (try? ApplePhotosStore(index: index).all()) ?? []
            return
        }
        if applePhotosObserver == nil {
            let o = ApplePhotosObserver { [weak self] in Task { @MainActor in self?.scheduleApplePhotosSync() } }
            PHPhotoLibrary.shared().register(o)
            applePhotosObserver = o
        }
        applePhotosTask?.cancel()
        let store = ApplePhotosStore(index: index)
        applePhotosTask = Task.detached(priority: .utility) { [weak self] in
            let start = Date()
            let assets = ApplePhotosLibrary.fetchAssets()
            guard !Task.isCancelled else { return }
            for chunk in stride(from: 0, to: assets.count, by: 500).map({ Array(assets[$0..<min($0 + 500, assets.count)]) }) {
                try? store.save(chunk, seen: start)
            }
            try? store.removeUnseen(before: start)
            await self?.reloadApplePhotos()
            // Sizes of originals (from PhotoKit's records, no download), then thumbnail hashes.
            let sizeless = ((try? store.all()) ?? []).filter { $0.size == 0 }.map(\.id)
            var sized: [ApplePhotoAsset] = []
            let byID = Dictionary(uniqueKeysWithValues: assets.map { ($0.id, $0) })
            for id in sizeless {
                if Task.isCancelled { return }
                if var a = byID[id] { a.size = ApplePhotosLibrary.originalSize(of: id); if a.size > 0 { sized.append(a) } }
                if sized.count >= 500 { try? store.save(sized, seen: start); sized = [] }
            }
            try? store.save(sized, seen: start)
            while !Task.isCancelled {
                if await self?.config.backgroundPaused ?? true { break }
                let ids = (try? store.needingHash(limit: 40)) ?? []
                if ids.isEmpty { break }
                for id in ids {
                    if Task.isCancelled { break }
                    try? store.setHash(ApplePhotosLibrary.thumbnailHash(of: id), for: id)
                }
            }
            await self?.reloadApplePhotos()
        }
    }

    /// Photos changes come in bursts (an import); one sync a few seconds after the last.
    func scheduleApplePhotosSync() {
        applePhotosSyncDebounce?.cancel()
        applePhotosSyncDebounce = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            self?.syncApplePhotos()
        }
    }

    func reloadApplePhotos() {
        applePhotos = (try? ApplePhotosStore(index: index).all()) ?? []
        recomputeAlreadyInPhotos()
    }

    /// Folder photos that are also in the Photos library (date, pixel size and picture agree).
    func recomputeAlreadyInPhotos() {
        let files = photos, assets = applePhotos
        guard !assets.isEmpty else { alreadyInPhotos = []; return }
        Task.detached(priority: .utility) {
            let found = ApplePhotosMatching.alreadyInPhotos(files, assets: assets)
            await MainActor.run { self.alreadyInPhotos = found }
        }
    }

    /// Parks folder copies of photos that are in Photos in Review (after the plan preview).
    func moveAlreadyInPhotosToReview(_ items: [AlreadyInPhotos]) {
        let paths = Set(items.map(\.file.path))
        moveToReview(items.map(\.file), folder: ReviewShelf.alreadyInPhotos, title: "Move copies already in Photos") { [weak self] in
            self?.alreadyInPhotos.removeAll { paths.contains($0.file.path) }
        }
    }

    func placeName(_ a: ApplePhotoAsset) -> String? {
        guard let lat = a.latitude, let lon = a.longitude else { return nil }
        return placeNames[PlaceClusters.key(latitude: lat, longitude: lon)]
    }

    func searchApplePhotos(_ filters: SearchFilters) -> [ApplePhotoAsset] {
        guard config.includeApplePhotos else { return [] }
        return applePhotos.filter { ApplePhotosMatching.matches($0, filters, placeName: placeName($0)) }
            .sorted { $0.bestDate > $1.bestDate }
    }
}

/// Tells the model when the Photos library changed (new photos imported, some deleted).
final class ApplePhotosObserver: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    let onChange: @Sendable () -> Void
    init(onChange: @escaping @Sendable () -> Void) { self.onChange = onChange }
    func photoLibraryDidChange(_ changeInstance: PHChange) { onChange() }
}
