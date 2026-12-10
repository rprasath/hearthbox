import Foundation

public struct ScanResult: Sendable, Equatable {
    public var added = 0
    public var changed = 0
    public var unchanged = 0
    public var removed = 0
    public var failed = 0
    /// Files whose content is only in iCloud: indexed from name, size and dates, never opened.
    public var inCloud = 0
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
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey,
                                      .contentModificationDateKey, .isPackageKey, .isHiddenKey]
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in true }) else { return result }

        var seen = 0
        for case let url as URL in walker {
            if isCancelled?() == true { return result }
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
                if shouldSkipFolder(path: url.standardizedFileURL.path, name: url.lastPathComponent,
                                    isPackage: values.isPackage == true, isHidden: values.isHidden == true, root: rootPath) {
                    walker.skipDescendants()
                }
                continue
            }
            guard values.isRegularFile == true || packageStats != nil, values.isHidden != true else { continue }
            let kind = FileKind(fileExtension: url.pathExtension)
            guard kinds.contains(kind) else { continue }
            let size = packageStats?.size ?? Int64(values.fileSize ?? 0)
            if kind == .photo && size < minPhotoBytes { continue }

            seen += 1
            if seen % 200 == 0 { progress?(ScanProgress(root: rootPath, filesSeen: seen, currentFile: url.lastPathComponent)) }

            let path = url.standardizedFileURL.path
            let modified = values.contentModificationDate ?? .distantPast
            // One lstat: is the content on this Mac, or only in iCloud? Never open a cloud-only file.
            let cloud = CloudFiles.isEvicted(path: path)
            if cloud { result.inCloud += 1 }
            do {
                let existing = try index.file(at: path)
                if let existing, existing.size == size, abs(existing.modified.timeIntervalSince(modified)) < 1 {
                    if existing.inCloud == cloud {
                        try index.markSeen(path: path, at: scanStart)
                        result.unchanged += 1
                        continue
                    }
                    if cloud {
                        // Same file, its content just left the Mac: keep its fingerprint and metadata.
                        try index.setCloud(true, path: path)
                        try index.markSeen(path: path, at: scanStart)
                        result.unchanged += 1
                        continue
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
                try index.upsert(file, seen: scanStart)
                if existing != nil { try index.markAnalysisStale(path: path) }
                if existing == nil { result.added += 1 } else { result.changed += 1 }
            } catch {
                result.failed += 1
            }
        }
        result.removed = try index.removeUnseen(root: rootPath, before: scanStart)
        progress?(ScanProgress(root: rootPath, filesSeen: seen, currentFile: ""))
        return result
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
    public func fingerprintQueued(limit: Int, isCancelled: (@Sendable () -> Bool)? = nil) throws -> Int {
        let batch = try index.filesNeedingFingerprint(limit: limit)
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
