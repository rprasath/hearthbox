import Foundation

/// Backup 1 and Backup 2 (plan v2): each is a drive with three folders, for Photos, Videos and
/// Documents. They copy the library (not the old source folders), each file once, checked by
/// fingerprint, with earlier versions kept. They must be on different physical drives, and not
/// on the library's drive.
public struct BackupTarget: Codable, Equatable, Sendable {
    /// The drive (its mount point, "/Volumes/Seagate").
    public var drive: String
    public var photos: String
    public var videos: String
    public var documents: String
    /// The physical disk, to tell Backup 1 and 2 apart from each other and from the library.
    public var physicalID: String?
    public var lastRun: Date?
    public var lastVerifiedFiles = 0

    public init(drive: String, photos: String? = nil, videos: String? = nil, documents: String? = nil, physicalID: String? = nil) {
        self.drive = drive
        let base = (drive as NSString).appendingPathComponent(BackupSets.folderName)
        self.photos = photos ?? (base as NSString).appendingPathComponent("Photos")
        self.videos = videos ?? (base as NSString).appendingPathComponent("Videos")
        self.documents = documents ?? (base as NSString).appendingPathComponent("Documents")
        self.physicalID = physicalID
    }

    public var name: String { (drive as NSString).lastPathComponent }
    public var folders: [String] { [photos, videos, documents] }
    public var isPluggedIn: Bool { FileManager.default.fileExists(atPath: drive) }

    public func folder(for kind: LibraryBases.Kind) -> String {
        switch kind {
        case .photos: return photos
        case .videos: return videos
        case .documents: return documents
        }
    }
}

public enum BackupSets {
    public static let folderName = "Hearthbox Backup"

    /// What goes where: each library base into its kind's folder. A videos base that is the photos
    /// base (settings from before 1.1) is backed up once, with the photos.
    public static func jobs(_ t: BackupTarget, photosBase: String?, videosBase: String?, documentsBase: String?) -> [(root: String, dest: String)] {
        var out: [(String, String)] = []
        if let p = photosBase { out.append((p, t.photos)) }
        if let v = videosBase, v != photosBase { out.append((v, t.videos)) }
        if let d = documentsBase { out.append((d, t.documents)) }
        return out
    }

    /// Why a drive can't be Backup N, or nil when it can.
    public static func problem(physicalID: String?, libraryPhysical: Set<String>, other: BackupTarget?) -> String? {
        guard let id = physicalID else { return nil }
        if libraryPhysical.contains(id) { return "This is the drive the library is on. A backup must be on another drive." }
        if let o = other, o.physicalID == id { return "This is the same drive as \(o.name), the other backup. Use a different drive so one failure can't take both." }
        return nil
    }

    /// Settings from before 1.4.0: the backup drive, the second backup place and pool drives
    /// become Backup 1 and 2 (the first two different drives), with the default folders.
    public static func migrate(backupFolder: String?, extraFolders: [String], poolMounts: [String],
                               volumeRoot: (String) -> String?, physical: (String) -> String?) -> (BackupTarget?, BackupTarget?) {
        var picked: [BackupTarget] = []
        for p in ([backupFolder].compactMap { $0 } + extraFolders + poolMounts) {
            guard let v = volumeRoot(p), v != "/" else { continue }
            let id = physical(v)
            if picked.contains(where: { $0.drive == v || (id != nil && $0.physicalID == id) }) { continue }
            picked.append(BackupTarget(drive: v, physicalID: id))
            if picked.count == 2 { break }
        }
        return (picked.first, picked.count > 1 ? picked[1] : nil)
    }

    /// Checked copies of each content on these backups' folders (0, 1 or 2), from the index.
    public static func copies(_ index: FileIndex, targets: [BackupTarget]) throws -> [String: Int] {
        var out: [String: Set<Int>] = [:]
        for (i, t) in targets.enumerated() {
            for folder in t.folders {
                for r in try index.db.query("SELECT sha256 FROM backups WHERE dest_root=?", [folder]) {
                    if let s = r.string("sha256") { out[s, default: []].insert(i) }
                }
            }
        }
        return out.mapValues(\.count)
    }

    /// How much a backup still needs (bytes and files), from the index.
    public static func status(_ index: FileIndex, _ t: BackupTarget, photosBase: String?, videosBase: String?, documentsBase: String?) throws -> BackupStatus {
        var s = BackupStatus()
        let engine = BackupEngine(index: index, flat: true)
        for j in jobs(t, photosBase: photosBase, videosBase: videosBase, documentsBase: documentsBase) {
            let one = try engine.status(roots: [j.root], destRoot: j.dest)
            s.totalFiles += one.totalFiles; s.totalBytes += one.totalBytes; s.backedUp += one.backedUp
            s.pendingFiles += one.pendingFiles; s.pendingBytes += one.pendingBytes
            s.pendingPhotos += one.pendingPhotos; s.pendingDocuments += one.pendingDocuments
            s.waitingForFingerprint += one.waitingForFingerprint; s.inCloud += one.inCloud
            if let l = one.lastBackup { s.lastBackup = max(s.lastBackup ?? l, l) }
        }
        return s
    }

    /// Backs up the library to one target. Stops at the first full drive.
    public static func run(_ index: FileIndex, _ t: BackupTarget, photosBase: String?, videosBase: String?, documentsBase: String?,
                           others: [BackupTarget] = [],
                           verifyFraction: Double = 1.0 / 30, versionPolicy: VersionPolicy? = VersionPolicy(),
                           progress: (@Sendable (Int, Int, String) -> Void)? = nil,
                           isCancelled: (@Sendable () -> Bool)? = nil) throws -> BackupReport {
        var total = BackupReport()
        let engine = BackupEngine(index: index, flat: true, adoptOtherCopies: true,
                                  keepRoots: Set((others + [t]).flatMap(\.folders)))
        for j in jobs(t, photosBase: photosBase, videosBase: videosBase, documentsBase: documentsBase) {
            if isCancelled?() == true { break }
            try FileManager.default.createDirectory(atPath: j.dest, withIntermediateDirectories: true)
            let r = try engine.run(roots: [j.root], destRoot: j.dest, verifyFraction: verifyFraction, versionPolicy: versionPolicy,
                                   progress: progress, isCancelled: isCancelled)
            total.copied += r.copied; total.copiedBytes += r.copiedBytes; total.relocated += r.relocated
            total.verified += r.verified; total.mismatched += r.mismatched; total.failed += r.failed
            total.inCloud += r.inCloud; total.versionsPruned += r.versionsPruned
            if r.full { total.full = true; break }
        }
        return total
    }
}
