import AppKit
import OrganizerCore

struct BaseInfo: Equatable {
    var path: String
    var drive: String
    var free: Int64
    var isICloud: Bool
}

/// The library's three bases: Documents, Photos and Videos, each a folder of its own on any drive.
extension AppModel {
    /// Folders a file moved into the library joins (each base, or the library folder holding it).
    var libraryNewRoots: [String] { config.organizeMode == .libraryFolder ? config.libraryRoots : [] }

    /// Where archived Photos items go: photos to the Photos base, videos to the Videos base.
    var reliefArchive: ReliefArchive? {
        config.photoLibraryRoot.map { ReliefArchive(index: index, photoRoot: $0, videoRoot: config.videoLibraryRoot) }
    }

    func base(_ kind: LibraryBases.Kind) -> String? {
        switch kind {
        case .documents: return config.documentLibraryRoot
        case .photos: return config.photoLibraryRoot
        case .videos: return config.videoLibraryRoot
        }
    }

    /// Path, drive, free space and iCloud badge of a base, from the last background read.
    func baseInfo(_ kind: LibraryBases.Kind) -> BaseInfo? {
        guard let p = base(kind) else { return nil }
        if let i = baseInfos[kind.rawValue], i.path == p { return i }
        return BaseInfo(path: p, drive: "…", free: 0, isICloud: LibraryBases.isICloud(p, home: homePath, syncedFolders: syncedFoldersCache))
    }

    /// Reads drives and the bases' drives in the background, then shows them.
    func refreshDriveFacts() {
        driveFactsTask?.cancel()
        let home = homePath
        let bases = LibraryBases.Kind.allCases.compactMap { k in base(k).map { (k, $0) } }
        let mine = Set(poolMembers.map(\.driveID)), me = MacID.current()
        driveFactsTask = Task.detached(priority: .userInitiated) {
            let probe = SystemVolumeProbe()
            let drives = probe.mounted()
            var infos: [String: BaseInfo] = [:]
            for (k, p) in bases {
                if Task.isCancelled { return }
                let isICloud = LibraryBases.isICloud(p, home: home, syncedFolders: probe.syncedFolders)
                // iCloud folders: free space is this Mac's disk (where the local copies are kept).
                let facts = probe.facts(for: isICloud ? home + "/Library" : LibraryBases.existingAncestor(p))
                infos[k.rawValue] = BaseInfo(path: p, drive: isICloud ? "iCloud Drive (on This Mac)" : (facts?.name ?? "Not connected"),
                                             free: facts?.free ?? 0, isICloud: isICloud)
            }
            let foreign = drives.compactMap { v -> (VolumeFacts, String)? in
                guard !mine.contains(v.volumeUUID), let owner = PoolStore.ownerMac(mountPath: v.mountPath), owner != me else { return nil }
                return (v, owner)
            }
            let synced = probe.syncedFolders
            await MainActor.run {
                self.mountedDrives = drives
                self.baseInfos = infos
                self.syncedFoldersCache = synced
                self.foreignPoolDrives = foreign
            }
        }
    }

    /// Defaults for a new setup (Documents in ~/Documents, photos and videos on the largest drive).
    func suggestedBases() -> [LibraryBases.Kind: String] {
        let pool = Set(poolMembers.map(\.mountPath))
        let drives = mountedDrives.map { LibraryBases.Candidate(mountPath: $0.mountPath, free: $0.free, isCloud: $0.physicalID.hasPrefix("cloud:")) }
        return LibraryBases.defaults(home: homePath, drives: drives, poolMounts: pool)
    }

    func useSuggestedBases() {
        let d = suggestedBases()
        config.organizeMode = .libraryFolder
        config.documentsBase = d[.documents]
        config.photosBase = d[.photos]
        config.videosBase = d[.videos]
        saveConfig()
        createBaseFolders()
        refreshDriveFacts()
        measureOneLibrary()
        refreshProtection()
    }

    /// Picks a folder for a base. Returns the path, or nil if cancelled.
    func pickBaseFolder(_ kind: LibraryBases.Kind) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use for \(kind.rawValue)"
        panel.message = kind == .documents
            ? "Choose the folder for your documents (Documents syncs to iCloud when Desktop & Documents is on)"
            : "Choose the folder for your \(kind.rawValue.lowercased()); a folder outside iCloud on a drive that stays connected is best"
        if let b = base(kind) { panel.directoryURL = URL(fileURLWithPath: LibraryBases.existingAncestor(b)) }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url.standardizedFileURL.path
    }

    /// Library files of this kind under the current base (what "Move existing files" would move).
    func filesInBase(_ kind: LibraryBases.Kind) -> [IndexedFile] {
        guard let old = base(kind) else { return [] }
        let shared = LibraryBases.Kind.allCases.contains { $0 != kind && base($0) == old }
        let files = ((try? index.files()) ?? []).filter { $0.path.hasPrefix(old + "/") && !$0.path.contains("/\(ReviewFolder.name)/") }
        guard shared else { return files }
        let livePhotoMovies = AssetGroups.companionPaths(in: files)
        return files.filter { f in
            switch kind {
            case .photos: return f.kind == .photo
            case .videos: return f.kind == .video && !livePhotoMovies.contains(f.path)
            case .documents: return f.kind != .photo && f.kind != .video
            }
        }
    }

    /// Sets a base. With `moveExisting`, the library's files of that kind follow (plan preview,
    /// one History batch, undoable); otherwise only new files go to the new base.
    func setBase(_ kind: LibraryBases.Kind, to path: String, moveExisting: Bool) {
        let old = base(kind)
        let toMove = moveExisting ? filesInBase(kind) : []
        switch kind {
        case .documents: config.documentsBase = path
        case .photos: config.photosBase = path
        case .videos: config.videosBase = path
        }
        config.organizeMode = .libraryFolder
        saveConfig()
        createBaseFolders()
        refreshDriveFacts()
        if let old, !toMove.isEmpty {
            var taken = Set<String>()
            let moves = toMove.map { f -> PlannedMove in
                let dest = FileMover.freePath(path + String(f.path.dropFirst(old.count)), taken: taken)
                taken.insert(dest)
                return PlannedMove(from: f.path, to: dest)
            }
            applyMoves(moves, title: "Move \(kind.rawValue.lowercased()) to the new folder",
                       label: "Moved \(moves.count.formatted()) \(kind.rawValue.lowercased()) to \((path as NSString).abbreviatingWithTildeInPath)",
                       newRoots: libraryNewRoots) { [weak self] in self?.scanAll() }
        } else {
            scanAll()
        }
        measureOneLibrary()
        refreshProtection()
    }

    /// "Photos" or "Videos" when that base is inside iCloud.
    var mediaBaseInICloud: String? {
        guard config.organizeMode == .libraryFolder, config.photosBase != nil || config.videosBase != nil else { return nil }
        let synced = syncedFoldersCache
        if let p = config.photosBase, LibraryBases.isICloud(p, home: homePath, syncedFolders: synced) { return "Photos" }
        if let v = config.videosBase, LibraryBases.isICloud(v, home: homePath, syncedFolders: synced) { return "Videos" }
        return nil
    }

    /// Base folders are created when chosen (an empty folder), so they can be scanned and measured.
    func createBaseFolders() {
        for k in LibraryBases.Kind.allCases {
            if let b = base(k), FileManager.default.fileExists(atPath: (b as NSString).deletingLastPathComponent) {
                try? FileManager.default.createDirectory(atPath: b, withIntermediateDirectories: true)
            }
        }
    }

    // MARK: Size preview

    /// What the previews need from the settings, taken on the main thread and used in the background.
    struct PreviewContext: Sendable {
        let bases: [String]
        let home: String
        let warnBytes: Int64
    }

    var previewContext: PreviewContext {
        PreviewContext(bases: config.libraryBases + config.libraryRoots, home: homePath,
                       warnBytes: Int64(config.pool.iCloudWarnGB * 1_000_000_000))
    }

    /// Runs in the background: reads sizes and free space (a stat per file, so never on the main thread).
    nonisolated static func sizePreview(_ items: [(to: String, size: Int64, kind: FileKind)], _ c: PreviewContext) -> LibraryBases.Preview {
        let probe = SystemVolumeProbe(home: c.home), synced = probe.syncedFolders, home = c.home
        var freeCache: [String: Int64] = [:]
        return LibraryBases.preview(items, bases: c.bases, free: { p in
            if let f = freeCache[p] { return f }
            let f = probe.facts(for: LibraryBases.existingAncestor(p)).map { f in
                f.physicalID.hasPrefix("cloud:") ? (probe.facts(for: home + "/Library")?.free ?? 0) : f.free
            } ?? 0
            freeCache[p] = f
            return f
        }, isICloud: { LibraryBases.isICloud($0, home: home, syncedFolders: synced) }, warnBytes: c.warnBytes)
    }

    /// Copy to the library: GB per base, upload to iCloud, room on each drive.
    nonisolated static func copyPreview(_ plan: [OneLibrary.PlannedCopy], _ c: PreviewContext) -> LibraryBases.Preview {
        // Only files that change drives need room; moves on the same drive are counted apart.
        var p = sizePreview(plan.filter { !$0.move }.map { p in (p.to, fileSize(p.from), FileKind(fileExtension: (p.from as NSString).pathExtension)) }, c)
        let moves = plan.filter(\.move)
        p.sameDriveFiles = moves.count
        p.sameDriveBytes = moves.reduce(0) { $0 + fileSize($1.from) }
        p.sameDriveTooFull = moves.first.flatMap { DiskSpace.free($0.to) }.map { $0 < LibraryBases.Preview.roomForFolders } ?? false
        return p
    }

    /// Moves into the library: what goes to each base, when files change drives or go into iCloud.
    nonisolated static func movePreview(_ moves: [PlannedMove], _ c: PreviewContext) -> LibraryBases.Preview? {
        let into = moves.filter { m in m.isMove && c.bases.contains { m.to.hasPrefix($0 + "/") } }
        guard !into.isEmpty else { return nil }
        let p = sizePreview(into.map { m in (m.to, fileSize(m.from), FileKind(fileExtension: (m.from as NSString).pathExtension)) }, c)
        return p.destinations.isEmpty ? nil : p
    }

    nonisolated static func fileSize(_ path: String) -> Int64 {
        Int64((try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)??.int64Value ?? 0)
    }

    // MARK: Backup of iCloud-only library files

    /// Library files only in iCloud are downloaded in small batches so the pool can copy them.
    func libraryCloudFetch() -> LibraryCloudFetch? {
        let home = homePath, synced = syncedFoldersCache
        let bases = config.libraryBases.filter { LibraryBases.isICloud($0, home: home, syncedFolders: synced) }
        guard !bases.isEmpty else { return nil }
        var f = LibraryCloudFetch(index: index, bases: bases, provider: SystemUbiquity(), free: { _ in
            SystemVolumeProbe().facts(for: home + "/Library")?.free ?? 0
        })
        f.allowLargeMedia = config.pool.downloadLargeFromICloud
        f.maxMediaBytes = Int64(config.pool.iCloudMediaLimitMB * 1_000_000)
        return f
    }
}
