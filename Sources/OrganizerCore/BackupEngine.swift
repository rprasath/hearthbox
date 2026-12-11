import Foundation

public struct BackupStatus: Sendable {
    public init() {}
    public var totalFiles = 0
    public var totalBytes: Int64 = 0
    public var backedUp = 0
    public var pendingFiles = 0
    public var pendingBytes: Int64 = 0
    public var pendingPhotos = 0
    public var pendingDocuments = 0
    /// Files not backed up yet because they still wait for their fingerprint (needed to verify the copy).
    public var waitingForFingerprint = 0
    /// Files only in iCloud: not copied (that would download them); iCloud holds their copy.
    public var inCloud = 0
    public var lastBackup: Date?
    public var lastVerified: Date?
    public var fractionBackedUp: Double { totalFiles == 0 ? 1 : Double(backedUp) / Double(totalFiles) }
}

public struct BackupReport: Sendable {
    public init() {}
    public var copied = 0
    public var copiedBytes: Int64 = 0
    /// Files that were moved or renamed on the Mac and were moved on the drive too, instead of copied again.
    public var relocated = 0
    public var verified = 0
    public var mismatched: [String] = []
    public var failed: [String] = []
    /// Files skipped because their content is only in iCloud.
    public var inCloud = 0
    /// Old "name (2)" copies moved into Versions (once per drive).
    public var versionsMigrated = 0
    /// Old versions removed by the keep policy.
    public var versionsPruned = 0
    /// Stopped because the backup drive is full.
    public var full = false
}

/// Keeps a second copy of every indexed file on another drive. Only new or changed files
/// are copied, every copy is checked against its fingerprint, and each run re-checks a
/// small slice of older copies so the whole drive is verified over time.
/// It never deletes a current copy; earlier versions of changed files are kept in Versions and
/// thinned out by the keep policy (daily, weekly, monthly).
public struct BackupEngine: Sendable {
    public let index: FileIndex
    /// Backup 1 and 2 (1.4.0): each library base is backed up into its own folder, so the files
    /// go straight into it (no folder named after the base).
    public var flat = false
    /// Earlier backup copies on the same drive (the old backup drive or pool folder) are moved into
    /// place instead of copied again, when their fingerprint matches.
    public var adoptOtherCopies = false
    /// Folders of active backups: their copies are never taken.
    public var keepRoots: Set<String> = []
    public init(index: FileIndex, flat: Bool = false, adoptOtherCopies: Bool = false, keepRoots: Set<String> = []) {
        self.index = index; self.flat = flat; self.adoptOtherCopies = adoptOtherCopies; self.keepRoots = keepRoots
    }

    /// Folder name used on the backup drive for each source root. Two roots with the same
    /// name (e.g. two "Photos" folders) get distinct names.
    public static func destinationNames(for roots: [String]) -> [String: String] {
        var used: [String: Int] = [:]
        var out: [String: String] = [:]
        for r in roots.sorted() {
            let base = (r as NSString).lastPathComponent
            let n = used[base, default: 0] + 1
            used[base] = n
            out[r] = n == 1 ? base : "\(base) \(n)"
        }
        return out
    }

    public func destinationPath(for f: IndexedFile, destRoot: String, names: [String: String]) -> String {
        if flat { return (destRoot as NSString).appendingPathComponent(f.relativePath) }
        let folder = names[f.root] ?? (f.root as NSString).lastPathComponent
        return (destRoot as NSString).appendingPathComponent("\(folder)/\(f.relativePath)")
    }

    public func status(roots: [String], destRoot: String) throws -> BackupStatus {
        var s = BackupStatus()
        let backed = try backupRows(destRoot: destRoot)
        for root in roots {
            for f in try index.files(root: root) {
                if f.inCloud { s.inCloud += 1; continue }
                if f.sha256.isEmpty { s.waitingForFingerprint += 1; continue }
                s.totalFiles += 1
                s.totalBytes += f.size
                if backed[f.path] == f.sha256 {
                    s.backedUp += 1
                } else {
                    s.pendingFiles += 1
                    s.pendingBytes += f.size
                    if f.kind == .photo || f.kind == .video { s.pendingPhotos += 1 }
                    if f.kind == .document { s.pendingDocuments += 1 }
                }
            }
        }
        let r = try index.db.query("SELECT MAX(copied_at) AS c, MAX(verified_at) AS v FROM backups WHERE dest_root=?", [destRoot]).first
        s.lastBackup = r?.date("c")
        s.lastVerified = r?.date("v")
        return s
    }

    private func backupRows(destRoot: String) throws -> [String: String] {
        var out: [String: String] = [:]
        for r in try index.db.query("SELECT path, sha256 FROM backups WHERE dest_root=?", [destRoot]) {
            if let p = r.string("path"), let h = r.string("sha256") { out[p] = h }
        }
        return out
    }

    public func run(roots: [String], destRoot: String, verifyFraction: Double = 1.0 / 30,
                    allFiles: Bool = false, codeProjects: Bool = false, excludedPaths: Set<String> = [],
                    versionPolicy: VersionPolicy? = VersionPolicy(),
                    progress: (@Sendable (Int, Int, String) -> Void)? = nil,
                    isCancelled: (@Sendable () -> Bool)? = nil) throws -> BackupReport {
        var report = BackupReport()
        let fm = FileManager.default
        let names = Self.destinationNames(for: roots)
        let backed = try backupRows(destRoot: destRoot)
        // Files still waiting for a fingerprint are copied on a later run, once they can be verified.
        let indexed = try roots.flatMap { try index.files(root: $0) }
        report.inCloud = indexed.filter(\.inCloud).count
        let indexedFiles = indexed.filter { !$0.sha256.isEmpty && !$0.inCloud }
        let livePaths = Set(indexed.map(\.path))

        // Old backup copies whose source is gone (moved/renamed on the Mac), by fingerprint.
        var orphanBySha: [String: (path: String, dest: String)] = [:]
        for r in try index.db.query("SELECT path, dest_path, sha256 FROM backups WHERE dest_root=?", [destRoot]) {
            guard let p = r.string("path"), let d = r.string("dest_path"), let h = r.string("sha256") else { continue }
            if !livePaths.contains(p) { orphanBySha[h] = (p, d) }
        }
        // Copies an earlier backup left on this same drive: moved into place, not copied again.
        var adoptable: [String: (path: String, destRoot: String, dest: String)] = [:]
        if adoptOtherCopies, let volume = DiskSpace.volumeRoot(destRoot) {
            let prefix = volume == "/" ? "/" : volume + "/"
            for r in try index.db.query("SELECT path, dest_root, dest_path, sha256 FROM backups WHERE dest_root != ? AND substr(dest_path, 1, ?) = ?",
                                        [destRoot, prefix.unicodeScalars.count, prefix]) {
                guard let p = r.string("path"), let dr = r.string("dest_root"), let d = r.string("dest_path"), let h = r.string("sha256"),
                      !d.hasPrefix(destRoot + "/"), !keepRoots.contains(dr) else { continue }
                adoptable[h] = (p, dr, d)
            }
        }

        // Copies of changed files used to be kept as "name (2)" next to them: move those to Versions once.
        let tracked = Set(try index.db.query(
            "SELECT dest_path FROM backups WHERE dest_root=? UNION SELECT dest_path FROM backup_extras WHERE dest_root=?",
            [destRoot, destRoot]).compactMap { $0.string("dest_path") })
        if FileManager.default.fileExists(atPath: destRoot) {
            report.versionsMigrated = (try? BackupVersions.moveNumberedCopies(destRoot: destRoot, trackedDestPaths: tracked)) ?? 0
        }

        let todo = indexedFiles.filter { backed[$0.path] != $0.sha256 || !fm.fileExists(atPath: destinationPath(for: $0, destRoot: destRoot, names: names)) }
        for (i, f) in todo.enumerated() {
            if isCancelled?() == true { break }
            progress?(i + 1, todo.count, f.name)
            let dest = destinationPath(for: f, destRoot: destRoot, names: names)
            if index.skipIfInCloud(f) { report.inCloud += 1; continue }
            do {
                try fm.createDirectory(atPath: (dest as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                if fm.fileExists(atPath: dest), (try? Fingerprint.sha256(of: URL(fileURLWithPath: dest))) == f.sha256 {
                    // Already on the drive (e.g. from an earlier install): just record it.
                    report.verified += 1
                } else if let orphan = orphanBySha[f.sha256], fm.fileExists(atPath: orphan.dest), !fm.fileExists(atPath: dest) {
                    try fm.moveItem(atPath: orphan.dest, toPath: dest)
                    try index.db.execute("DELETE FROM backups WHERE path=? AND dest_root=?", [orphan.path, destRoot])
                    orphanBySha[f.sha256] = nil
                    report.relocated += 1
                } else if let a = adoptable[f.sha256], fm.fileExists(atPath: a.dest), !fm.fileExists(atPath: dest),
                          (try? Fingerprint.sha256(of: URL(fileURLWithPath: a.dest))) == f.sha256 {
                    try fm.moveItem(atPath: a.dest, toPath: dest)
                    try index.db.execute("DELETE FROM backups WHERE path=? AND dest_root=?", [a.path, a.destRoot])
                    adoptable[f.sha256] = nil
                    report.relocated += 1
                } else {
                    if let free = DiskSpace.free(destRoot), free < f.size + DiskSpace.minimumFree {
                        report.failed.append(f.path)
                        report.full = true
                        break
                    }
                    try copyVerified(from: f.path, to: dest, expectedSha: f.sha256, destRoot: destRoot)
                    report.copied += 1
                    report.copiedBytes += f.size
                }
                try index.db.execute("""
                    INSERT OR REPLACE INTO backups (path, dest_root, dest_path, sha256, copied_at, verified_at)
                    VALUES (?,?,?,?,?,?)
                    """, [f.path, destRoot, dest, f.sha256, Date(), Date()])
            } catch {
                report.failed.append(f.path)
            }
        }

        if allFiles || codeProjects, isCancelled?() != true {
            progress?(todo.count, todo.count, "Other files")
            // With only code projects on, ordinary other files are not wanted: only files inside projects.
            report.copied += try runOtherFiles(roots: roots, destRoot: destRoot, indexed: livePaths, excludedPaths: excludedPaths,
                                               codeProjects: codeProjects, onlyInsideProjects: !allFiles,
                                               isCancelled: isCancelled, failed: &report.failed)
        }
        if let versionPolicy, isCancelled?() != true {
            report.versionsPruned = (try? BackupVersions.prune(destRoot: destRoot, policy: versionPolicy)) ?? 0
        }

        // Rolling check of older copies.
        let total = Int(try index.db.query("SELECT COUNT(*) AS n FROM backups WHERE dest_root=?", [destRoot]).first?.int("n") ?? 0)
        let slice = max(20, Int((Double(total) * verifyFraction).rounded(.up)))
        for r in try index.db.query("SELECT path, dest_path, sha256 FROM backups WHERE dest_root=? ORDER BY verified_at LIMIT ?", [destRoot, slice]) {
            if isCancelled?() == true { break }
            guard let p = r.string("path"), let d = r.string("dest_path"), let h = r.string("sha256") else { continue }
            if (try? Fingerprint.sha256(of: URL(fileURLWithPath: d))) == h {
                try index.db.execute("UPDATE backups SET verified_at=? WHERE path=? AND dest_root=?", [Date(), p, destRoot])
                report.verified += 1
            } else {
                // Damaged or missing on the drive: forget it so the next backup copies it again.
                try index.db.execute("DELETE FROM backups WHERE path=? AND dest_root=?", [p, destRoot])
                report.mismatched.append(p)
            }
        }
        return report
    }

    /// Copies to a temporary name, checks the fingerprint, then renames into place.
    func copyVerified(from: String, to: String, expectedSha: String, destRoot: String) throws {
        let fm = FileManager.default
        let tmp = to + ".organizer-partial"
        try? fm.removeItem(atPath: tmp)
        try fm.copyItem(atPath: from, toPath: tmp)
        guard try Fingerprint.sha256(of: URL(fileURLWithPath: tmp)) == expectedSha else {
            try? fm.removeItem(atPath: tmp)
            throw CocoaError(.fileWriteUnknown)
        }
        if fm.fileExists(atPath: to) {
            // The source changed: the old copy goes to Versions rather than being overwritten.
            try BackupVersions.keepPrevious(to, destRoot: destRoot)
        }
        try fm.moveItem(atPath: tmp, toPath: to)
    }
}
