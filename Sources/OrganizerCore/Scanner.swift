import Foundation

public struct ScanResult: Sendable, Equatable {
    public var added = 0
    public var changed = 0
    public var unchanged = 0
    public var removed = 0
    public var failed = 0
    /// Files whose content is only in iCloud: indexed from name, size and dates, never opened.
    public var inCloud = 0
    /// Why the scan stopped early ("The disk with Hearthbox's index is full"), if it did.
    public var stopped: String?
    public var total: Int { added + changed + unchanged }
    public init() {}
}

public struct ScanProgress: Sendable {
    public var root: String
    public var filesSeen: Int
    public var currentFile: String
}

/// Phase 1 of scanning: walks a folder fast and records each photo, video and document with its
/// size, date and cheap photo metadata (EXIF date, size, GPS). Fingerprints and perceptual hashes
/// are left for the background queue (`Fingerprinter`), so the library is usable within minutes
/// even for a whole Mac. A file whose size and modified date have not changed is not looked at again.
public struct Scanner: Sendable {
    /// Folder names the scanner never enters, wherever they are.
    public static let skippedFolderNames: Set<String> = [
        ReviewFolder.name, ReviewFolder.legacyName, "node_modules", ".git", ".svn", ".hg", ".Trash", ".Trashes",
        "Caches", "Cache", "cache", ".cache", "DerivedData", "Pods", ".build", "__pycache__", ".venv", "venv",
        // Time Machine and iPhone/iPad backups
        "Backups.backupdb", "MobileSync",
        // Volume bookkeeping
        ".Spotlight-V100", ".fseventsd", ".DocumentRevisions-V100", ".TemporaryItems",
        // Backup 1 and 2's folder on a drive
        BackupSets.folderName,
    ]

    /// Folder names skipped when they sit directly in the home folder, the startup disk or the
    /// top of a drive: the system's and apps' own files, not the user's.
    public static let skippedTopLevelNames: Set<String> = ["Library", "Applications", "System", "private", "usr", "bin",
                                                           "sbin", "opt", "cores", "Volumes", "dev"]

    /// The app skips images smaller than this: icons, emoji and web thumbnails.
    public static let iconSizeLimit: Int64 = 20 * 1024

    public let index: FileIndex
    /// Only files of these kinds are indexed.
    public var kinds: Set<FileKind>
    /// Folders never entered (absolute paths): the backup copy, other chosen folders nested in this one, Review.
    public var excludedPaths: Set<String>
    /// Photos smaller than this are not indexed. The app passes `iconSizeLimit`.
    public var minPhotoBytes: Int64
    /// The home folder; its own Library/Applications folders are always skipped.
    public var homePath: String
    /// Folders you chose yourself: never treated as a code project, app library or VM.
    public var explicitPaths: Set<String> = []

    public init(index: FileIndex, kinds: Set<FileKind> = [.photo, .video, .document], excludedPaths: Set<String> = [],
                minPhotoBytes: Int64 = 0,
                homePath: String = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path) {
        self.index = index
        self.kinds = kinds
        self.excludedPaths = excludedPaths
        self.minPhotoBytes = minPhotoBytes
        self.homePath = homePath
    }

    /// True for folders the scanner must not enter. `root` is the folder being scanned.
    public func shouldSkipFolder(path: String, name: String, isPackage: Bool, isHidden: Bool, root: String) -> Bool {
        if isHidden || name.hasPrefix(".") || isPackage { return true }
        if Self.skippedFolderNames.contains(name) { return true }
        if excludedPaths.contains(path) { return true }
        let parent = (path as NSString).deletingLastPathComponent
        if Self.skippedTopLevelNames.contains(name),
           parent == homePath || parent == "/" || Self.isVolumeRoot(parent) {
            return true
        }
        return false
    }

    /// "/Volumes/MyDrive" is the top of a drive.
    static func isVolumeRoot(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        return parts.count == 2 && parts[0] == "Volumes"
    }

    public func scan(root: URL, progress: (@Sendable (ScanProgress) -> Void)? = nil,
                     isCancelled: (@Sendable () -> Bool)? = nil) throws -> ScanResult {
        let rootPath = root.standardizedFileURL.path
        let scanStart = Date()
        var result = ScanResult()
        guard walk(root, rootPath: rootPath, scanStart: scanStart, result: &result, progress: progress,
                   isCancelled: isCancelled), result.stopped == nil else { return result }
        result.removed = try index.removeUnseen(root: rootPath, before: scanStart)
        try ScanUnits.removeUnseen(root: rootPath, before: scanStart, index: index)
        return result
    }

    /// Brings the index up to date for paths a folder watcher reported, without walking the whole
    /// root: a file is looked at again (or dropped when it is gone), a folder is walked and files
    /// that left it are dropped. Paths inside skipped folders (hidden, Review, backup, apps) are ignored.
    public func update(paths: [String], root: URL) throws -> ScanResult {
        let rootPath = root.standardizedFileURL.path
        let scanStart = Date()
        var result = ScanResult()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey,
                                         .isPackageKey, .isHiddenKey]
        for raw in paths {
            let path = (raw as NSString).standardizingPath
            guard path == rootPath || path.hasPrefix(rootPath + "/"), !isInsideSkippedFolder(path, rootPath: rootPath) else { continue }
            let url = URL(fileURLWithPath: path)
            guard var values = try? url.resourceValues(forKeys: keys) else {
                // Gone (deleted, or moved away): forget it and anything that was inside it.
                result.removed += try index.removeTree(path)
                continue
            }
            if values.isDirectory == true, !DocumentPackages.isDocument(url) {
                if path != rootPath, shouldSkipFolder(path: path, name: url.lastPathComponent, isPackage: values.isPackage == true,
                                                      isHidden: values.isHidden == true, root: rootPath) { continue }
                if path != rootPath, !explicitPaths.contains(path), let unit = ScanUnits.detect(path) {
                    // Became a code project (or is an app library / VM): keep it whole, forget what was inside.
                    result.removed += try index.removeTree(path)
                    let sz = ScanUnits.size(of: path)
                    try ScanUnits.save(ScanUnit(path: path, root: rootPath, kind: unit.0, label: unit.1, size: sz.bytes, sizeCapped: sz.capped), index: index)
                    continue
                }
                guard walk(url, rootPath: rootPath, scanStart: scanStart, result: &result, progress: nil, isCancelled: nil) else { continue }
                result.removed += try index.removeUnseen(root: rootPath, under: path, before: scanStart)
                continue
            }
            var packageStats: (size: Int64, modified: Date)?
            if values.isDirectory == true {
                packageStats = DocumentPackages.stats(url)
                values.contentModificationDate = packageStats?.modified ?? values.contentModificationDate
            }
            guard values.isRegularFile == true || packageStats != nil, values.isHidden != true,
                  !url.lastPathComponent.hasPrefix(".") else { continue }
            record(url, values: values, packageStats: packageStats, rootPath: rootPath, scanStart: scanStart, result: &result)
        }
        return result
    }

    /// True when a folder between `rootPath` and `path` is one the scanner never enters, so a
    /// watcher event from there is ignored. An app or other package on the way counts too.
    public func isInsideSkippedFolder(_ path: String, rootPath: String) -> Bool {
        guard path.hasPrefix(rootPath + "/") else { return false }
        var folder = rootPath
        let parts = path.dropFirst(rootPath.count + 1).split(separator: "/").dropLast()
        for part in parts {
            folder += "/" + part
            let name = String(part)
            if DocumentPackages.extensions.contains((name as NSString).pathExtension.lowercased()) { return false }
            let isPackage = FolderWatchPlanner.packageExtensions.contains((name as NSString).pathExtension.lowercased())
            if shouldSkipFolder(path: folder, name: name, isPackage: isPackage, isHidden: false, root: rootPath) { return true }
            if !explicitPaths.contains(folder), ScanUnits.detect(folder) != nil { return true }
        }
        return false
    }

    /// Walks `start` (the root or a folder in it) and records each file. False when cancelled.
    private func walk(_ start: URL, rootPath: String, scanStart: Date, result: inout ScanResult,
                      progress: (@Sendable (ScanProgress) -> Void)?, isCancelled: (@Sendable () -> Bool)?) -> Bool {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey,
                                      .contentModificationDateKey, .isPackageKey, .isHiddenKey]
        guard let walker = FileManager.default.enumerator(
            at: start, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in true }) else { return true }

        var seen = 0
        // Writes go to the index in batches (one transaction each, a few hundred files or half a
        // second): much faster on big drives, and the index is only locked while writing.
        let buffer = WriteBuffer(index: index)
        var lastProgress = Date.distantPast
        defer { if result.stopped == nil { do { try buffer.flush() } catch { result.stopped = Self.stopReason(error) } } }
        for case let url as URL in walker {
            if isCancelled?() == true { return false }
            if result.stopped != nil { return true }
            guard var values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            // A Pages, Keynote or Numbers document saved as a package (a folder Finder shows as one
            // file) is one document, not a folder to skip.
            var packageStats: (size: Int64, modified: Date)?
            // (By extension, so it works even on a Mac without Pages installed.)
            if values.isDirectory == true, values.isHidden != true, DocumentPackages.isDocument(url) {
                walker.skipDescendants()
                packageStats = DocumentPackages.stats(url)
                values.contentModificationDate = packageStats?.modified ?? values.contentModificationDate
            } else if values.isDirectory == true {
                let path = url.standardizedFileURL.path
                let hiddenOrExcluded = values.isHidden == true || url.lastPathComponent.hasPrefix(".") || excludedPaths.contains(path)
                if !hiddenOrExcluded, !explicitPaths.contains(path), let unit = ScanUnits.detect(path) {
                    // A code project, app library or VM: listed as one item, nothing inside is indexed.
                    walker.skipDescendants()
                    let s = ScanUnits.size(of: path)
                    try? ScanUnits.save(ScanUnit(path: path, root: rootPath, kind: unit.0, label: unit.1, size: s.bytes, sizeCapped: s.capped),
                                        index: index, at: scanStart)
                } else if shouldSkipFolder(path: path, name: url.lastPathComponent,
                                           isPackage: values.isPackage == true, isHidden: values.isHidden == true, root: rootPath) {
                    walker.skipDescendants()
                }
                continue
            }
            guard values.isRegularFile == true || packageStats != nil, values.isHidden != true else { continue }
            if record(url, values: values, packageStats: packageStats, rootPath: rootPath, scanStart: scanStart, result: &result, buffer: buffer) {
                seen += 1
                // At most four progress updates a second: each one redraws the window.
                if seen % 50 == 0, Date().timeIntervalSince(lastProgress) >= 0.25 {
                    lastProgress = Date()
                    progress?(ScanProgress(root: rootPath, filesSeen: seen, currentFile: url.lastPathComponent))
                }
            }
            do { try buffer.flushIfDue() } catch { result.stopped = Self.stopReason(error); return true }
        }
        progress?(ScanProgress(root: rootPath, filesSeen: seen, currentFile: ""))
        return true
    }

    /// Adds, updates or marks as seen one file. False when the file is not one the index keeps.
    @discardableResult
    private func record(_ url: URL, values: URLResourceValues, packageStats: (size: Int64, modified: Date)?,
                        rootPath: String, scanStart: Date, result: inout ScanResult, buffer: WriteBuffer? = nil) -> Bool {
        let write: (@escaping (FileIndex) throws -> Void) throws -> Void = { op in
            if let buffer { buffer.add(op) } else { try op(index) }
        }
        let kind = FileKind(fileExtension: url.pathExtension)
        guard kinds.contains(kind) else { return false }
        let size = packageStats?.size ?? Int64(values.fileSize ?? 0)
        if kind == .photo && size < minPhotoBytes { return false }

        let path = url.standardizedFileURL.path
        let modified = values.contentModificationDate ?? .distantPast
        // One lstat: is the content on this Mac, or only in iCloud? Never open a cloud-only file.
        let cloud = CloudFiles.isEvicted(path: path)
        if cloud { result.inCloud += 1 }
        do {
            let existing = try index.file(at: path)
            if let existing, existing.size == size, abs(existing.modified.timeIntervalSince(modified)) < 1 {
                if existing.inCloud == cloud {
                    try write { try $0.markSeen(path: path, at: scanStart) }
                    result.unchanged += 1
                    return true
                }
                if cloud {
                    // Same file, its content just left the Mac: keep its fingerprint and metadata.
                    try write { try $0.setCloud(true, path: path); try $0.markSeen(path: path, at: scanStart) }
                    result.unchanged += 1
                    return true
                }
                // Downloaded again: read it like a new file below.
            }
            // New or changed: (re)enters the background queue with no fingerprint.
            var file = IndexedFile(path: path, root: rootPath, size: size, modified: modified, sha256: "", kind: kind,
                                   inCloud: cloud)
            if cloud, let existing, existing.size == size {
                // Keep what was read while the file was on the Mac.
                file.captured = existing.captured
                file.pixelWidth = existing.pixelWidth
                file.pixelHeight = existing.pixelHeight
                file.latitude = existing.latitude
                file.longitude = existing.longitude
                file.cameraModel = existing.cameraModel
            }
            if kind == .photo && !cloud {
                let m = PhotoMetadata.read(from: url)
                file.captured = m.captured
                file.pixelWidth = m.pixelWidth
                file.pixelHeight = m.pixelHeight
                file.latitude = m.latitude
                file.longitude = m.longitude
                file.cameraModel = m.cameraModel
            }
            let stale = existing != nil, f = file
            try write { try $0.upsert(f, seen: scanStart); if stale { try $0.markAnalysisStale(path: path) } }
            if existing == nil { result.added += 1 } else { result.changed += 1 }
        } catch {
            result.failed += 1
        }
        return true
    }
}

/// Phase 2a of scanning, run by the background queue: computes the SHA-256 fingerprint of
/// queued files, plus the perceptual hash for photos. Each batch is one transaction.
public struct Fingerprinter: Sendable {
    public let index: FileIndex
    public var computePerceptualHash = true
    public init(index: FileIndex) { self.index = index }

    /// Fingerprints up to `limit` queued files. Returns how many left the queue; 0 means it is empty.
    @discardableResult
    public func fingerprintQueued(limit: Int, kinds: Set<FileKind>? = nil, isCancelled: (@Sendable () -> Bool)? = nil) throws -> Int {
        let batch = try index.filesNeedingFingerprint(limit: limit, kinds: kinds)
        var results: [(path: String, sha: String, phash: UInt64?)] = []
        var missing: [String] = []
        for f in batch {
            if isCancelled?() == true { break }
            guard FileManager.default.fileExists(atPath: f.path) else { missing.append(f.path); continue }
            // Only in iCloud: leaves the queue without a fingerprint (so it is never called a
            // duplicate or backed up) until a scan sees it back on the Mac.
            if index.skipIfInCloud(f) { results.append((f.path, "", nil)); continue }
            let sha = (try? Fingerprint.sha256(of: f.url)) ?? ""
            let phash = (computePerceptualHash && f.kind == .photo && !sha.isEmpty) ? PerceptualHash.dHash(of: f.url) : nil
            results.append((f.path, sha, phash))
        }
        let now = Date()
        try index.db.transaction {
            for r in results { try index.setFingerprint(path: r.path, sha256: r.sha, perceptualHash: r.phash, at: now) }
            for p in missing { try index.remove(path: p) }
        }
        return results.count + missing.count
    }

    /// Runs the queue until it is empty. Used by tests and command-line tools.
    public func fingerprintAll(batchSize: Int = 100) throws {
        while try fingerprintQueued(limit: batchSize) > 0 {}
    }
}

extension Scanner {
    static func stopReason(_ error: Error) -> String {
        isDiskFullError(error) ? "The disk with Hearthbox's index is full. Free some space, then scan again."
                               : "The index could not be written (\(error.localizedDescription))."
    }
}

/// Index writes gathered during a scan and done together in one transaction.
final class WriteBuffer {
    let index: FileIndex
    private var ops: [(FileIndex) throws -> Void] = []
    private var since = Date()
    static let maxOps = 500
    static let maxSeconds = 0.5

    init(index: FileIndex) { self.index = index }

    func add(_ op: @escaping (FileIndex) throws -> Void) { ops.append(op) }

    func flushIfDue() throws {
        if ops.count >= Self.maxOps || (!ops.isEmpty && Date().timeIntervalSince(since) >= Self.maxSeconds) { try flush() }
    }

    func flush() throws {
        since = Date()
        guard !ops.isEmpty else { return }
        let batch = ops
        ops = []
        let index = self.index
        try index.db.transaction { for op in batch { try op(index) } }
    }
}
