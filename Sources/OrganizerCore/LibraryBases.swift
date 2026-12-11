import Foundation

/// The library's three bases (Documents, Photos, Videos): defaults for a new setup, whether a
/// folder syncs to iCloud, and what a copy or move into them will take.
public enum LibraryBases {
    public enum Kind: String, CaseIterable, Sendable, Identifiable {
        case documents = "Documents", photos = "Photos", videos = "Videos"
        public var id: String { rawValue }
        public var folderName: String {
            switch self {
            case .documents: return "Documents"
            case .photos: return "Hearthbox Photos"
            case .videos: return "Hearthbox Videos"
            }
        }
    }

    /// A drive that could hold photos or videos.
    public struct Candidate: Equatable, Sendable {
        public let mountPath: String
        public let free: Int64
        public let isCloud: Bool
        public init(mountPath: String, free: Int64, isCloud: Bool = false) {
            self.mountPath = mountPath; self.free = free; self.isCloud = isCloud
        }
    }

    /// Defaults for a new setup: documents in ~/Documents (which syncs through iCloud when Desktop &
    /// Documents is on); photos and videos in their own folder on the largest drive that is not
    /// iCloud and not a backup-pool drive, else in ~/Pictures and ~/Movies.
    public static func defaults(home: String, drives: [Candidate], poolMounts: Set<String>) -> [Kind: String] {
        let best = drives.filter { !$0.isCloud && !poolMounts.contains($0.mountPath) && $0.mountPath != "/" }
            .max { $0.free < $1.free }
        func onDrive(_ k: Kind, fallback: String) -> String {
            if let b = best { return (b.mountPath as NSString).appendingPathComponent(k.folderName) }
            return ((home as NSString).appendingPathComponent(fallback) as NSString).appendingPathComponent(k.folderName)
        }
        return [.documents: (home as NSString).appendingPathComponent("Documents"),
                .photos: onDrive(.photos, fallback: "Pictures"),
                .videos: onDrive(.videos, fallback: "Movies")]
    }

    /// Whether files in `path` sync to iCloud: inside iCloud Drive, or inside Desktop or Documents
    /// while "Desktop & Documents Folders" is on (`syncedFolders`).
    public static func isICloud(_ path: String, home: String, syncedFolders: [String]) -> Bool {
        if path.hasPrefix(home + "/Library/Mobile Documents/") || path == home + "/Library/Mobile Documents" { return true }
        return syncedFolders.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// Desktop and Documents, when iCloud syncs them on this Mac.
    public static func syncedFolders(home: String) -> [String] {
        ["Desktop", "Documents"].map { (home as NSString).appendingPathComponent($0) }.filter { p in
            (try? URL(fileURLWithPath: p).resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true
        }
    }

    // MARK: Size preview

    public struct Destination: Equatable, Sendable, Identifiable {
        public var id: String { root }
        public let root: String
        public var files = 0
        public var bytes: Int64 = 0
        public var free: Int64 = 0
        public var isICloud = false
        /// Photos and videos among them (better kept outside iCloud).
        public var mediaBytes: Int64 = 0
        public var shortBytes: Int64 { max(0, bytes - free) }
    }

    public struct Preview: Equatable, Sendable {
        public var destinations: [Destination] = []
        public var iCloudWarnBytes: Int64 = 5_000_000_000
        public init(destinations: [Destination] = []) { self.destinations = destinations }
        /// Files moved on the drive they are already on: they need no space.
        public var sameDriveFiles = 0
        public var sameDriveBytes: Int64 = 0
        /// The drive the moves happen on has (almost) no free space: macOS needs a little to make folders.
        public var sameDriveTooFull = false
        public static let roomForFolders: Int64 = 50_000_000
        public var totalBytes: Int64 { destinations.reduce(0) { $0 + $1.bytes } }
        /// What would be uploaded to iCloud.
        public var iCloudBytes: Int64 { destinations.filter(\.isICloud).reduce(0) { $0 + $1.bytes } }
        /// Amber: more than the set amount going into iCloud.
        public var iCloudWarning: Bool { iCloudBytes > iCloudWarnBytes }
        /// Blocked: a destination's drive does not have the room.
        public var blocked: Bool { destinations.contains { $0.shortBytes > 0 } }

        /// Plain-English lines for the preview.
        public var lines: [String] {
            var out: [String] = []
            if sameDriveFiles > 0 {
                out.append("\(sameDriveFiles.formatted()) \(sameDriveFiles == 1 ? "file moves" : "files move") on the same drive (\(Self.gb(sameDriveBytes))): 0 GB needed")
                if sameDriveTooFull {
                    out.append("That drive is completely full. Free about \(Self.gb(Self.roomForFolders)) on it first (for example by emptying the Trash) so the library's folders can be made.")
                }
            }
            out += destinations.map { d -> String in
                let verb = sameDriveFiles > 0 ? " copied" : ""
                var s = "\(d.files.formatted()) \(d.files == 1 ? "file" : "files")\(verb), \(Self.gb(d.bytes)) → \(d.root)"
                if d.isICloud { s += " (iCloud: \(Self.gb(d.bytes)) to upload)" }
                if d.shortBytes > 0 { s += " — \(Self.gb(d.shortBytes)) short on that drive" }
                return s
            }
            if iCloudWarning {
                var w = "\(Self.gb(iCloudBytes)) would go into iCloud; your iCloud plan may fill up."
                if destinations.contains(where: { $0.isICloud && $0.mediaBytes > 0 }) {
                    w += " Photos and videos are better kept in a folder outside iCloud."
                }
                out.append(w)
            }
            return out
        }

        public static func gb(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
    }

    /// Per destination base: how many files and bytes go there, its free space, and whether it is in iCloud.
    /// `moves` are (to, size, kind); the destination of each is the base that holds `to`.
    public static func preview(_ moves: [(to: String, size: Int64, kind: FileKind)], bases: [String],
                               free: (String) -> Int64, isICloud: (String) -> Bool,
                               warnBytes: Int64 = 5_000_000_000) -> Preview {
        var byRoot: [String: Destination] = [:]
        var order: [String] = []
        for m in moves {
            let root = bases.filter { m.to.hasPrefix($0 + "/") }.max { $0.count < $1.count }
                ?? (m.to as NSString).deletingLastPathComponent
            if byRoot[root] == nil {
                order.append(root)
                byRoot[root] = Destination(root: root, free: free(root), isICloud: isICloud(root))
            }
            byRoot[root]!.files += 1
            byRoot[root]!.bytes += m.size
            if m.kind == .photo || m.kind == .video { byRoot[root]!.mediaBytes += m.size }
        }
        var p = Preview(destinations: order.compactMap { byRoot[$0] })
        p.iCloudWarnBytes = warnBytes
        return p
    }
}

// MARK: Evicted library documents, downloaded for backup

/// Downloads iCloud items (Optimize Mac Storage) and says whether they are on the Mac.
public protocol UbiquityProviding: Sendable {
    func isEvicted(_ path: String) -> Bool
    func startDownloading(_ path: String) throws
}

public struct SystemUbiquity: UbiquityProviding {
    public init() {}
    public func isEvicted(_ path: String) -> Bool { CloudFiles.isEvictedNow(URL(fileURLWithPath: path)) }
    public func startDownloading(_ path: String) throws {
        try FileManager.default.startDownloadingUbiquitousItem(at: URL(fileURLWithPath: path))
    }
}

/// A library base in iCloud with Optimize Mac Storage has files whose content is only in iCloud;
/// scans never read those. For the backup pool, files inside the library's bases are brought down in
/// small batches: documents always, photos and videos only up to a size (larger ones wait for the
/// user's OK), and only while the drive keeps its reserve free. Once on the Mac, a file is
/// fingerprinted and the pool copies it like any other.
public struct LibraryCloudFetch: Sendable {
    public let index: FileIndex
    public let bases: [String]
    public let provider: UbiquityProviding
    public var batch = 10
    public var maxMediaBytes: Int64 = 100_000_000
    public var allowLargeMedia = false
    /// Free space kept on the drive.
    public var reserveBytes: Int64 = 10_000_000_000
    public let free: @Sendable (String) -> Int64

    public init(index: FileIndex, bases: [String], provider: UbiquityProviding, free: @escaping @Sendable (String) -> Int64) {
        self.index = index; self.bases = bases; self.provider = provider; self.free = free
    }

    public struct Report: Equatable, Sendable {
        public var requested = 0
        public var arrived = 0
        /// Still only in iCloud: waiting, too large without an OK, or no room.
        public var waiting = 0
        public var tooLarge = 0
        public var noRoom = 0
    }

    public func evicted() throws -> [IndexedFile] {
        try bases.flatMap { b in
            try index.db.query("SELECT * FROM files WHERE cloud=1 AND (path LIKE ? ESCAPE '\\')", [Self.like(b) + "/%"]).map(FileIndex.decode)
        }
    }

    static func like(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
    }

    public func step() throws -> Report {
        var rep = Report()
        let files = try evicted().sorted { ($0.kind == .document ? 0 : 1, $0.size) < ($1.kind == .document ? 0 : 1, $1.size) }
        var budget: [String: Int64] = [:]
        for f in files {
            if !provider.isEvicted(f.path) {
                // On the Mac now: fingerprint it so the pool can copy it.
                try index.setCloud(false, path: f.path)
                if f.kind == .document, let sha = try? Fingerprint.sha256(of: f.url) {
                    try index.setFingerprint(path: f.path, sha256: sha, perceptualHash: nil)
                } else {
                    // Photos and videos: the fingerprint queue reads them (with the look-alike hash).
                    try index.db.execute("UPDATE files SET fingerprinted=NULL WHERE path=?", [f.path])
                }
                rep.arrived += 1
                continue
            }
            rep.waiting += 1
            if f.kind != .document && f.size > maxMediaBytes && !allowLargeMedia { rep.tooLarge += 1; continue }
            guard rep.requested < batch else { continue }
            let base = bases.filter { f.path.hasPrefix($0 + "/") }.max { $0.count < $1.count } ?? f.root
            let room = budget[base] ?? (free(base) - reserveBytes)
            guard room >= f.size else { rep.noRoom += 1; continue }
            budget[base] = room - f.size
            if (try? provider.startDownloading(f.path)) != nil { rep.requested += 1 }
        }
        return rep
    }
}

extension LibraryBases {
    /// The nearest folder that exists (a base not created yet is measured on its drive).
    public static func existingAncestor(_ path: String) -> String {
        var p = path
        while p.count > 1 && !FileManager.default.fileExists(atPath: p) { p = (p as NSString).deletingLastPathComponent }
        return p
    }
}

/// Free space checks before writing: a full disk stops the job with a message instead of failing
/// file after file (or crashing).
public enum DiskSpace {
    /// Below this, Hearthbox stops writing to that disk.
    public static let minimumFree: Int64 = 500_000_000

    public static func free(_ path: String) -> Int64? {
        let url = URL(fileURLWithPath: LibraryBases.existingAncestor(path))
        guard let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) else { return nil }
        return max(v.volumeAvailableCapacityForImportantUsage ?? 0, Int64(v.volumeAvailableCapacity ?? 0))
    }

    public static func isLow(_ path: String, needing bytes: Int64 = 0) -> Bool {
        guard let f = free(path) else { return false }
        return f < minimumFree + bytes
    }

    /// The mount point of the volume holding `path` ("/" for the startup disk).
    public static func volumeRoot(_ path: String) -> String? {
        let url = URL(fileURLWithPath: LibraryBases.existingAncestor(path))
        return (try? url.resourceValues(forKeys: [.volumeURLKey]))?.volume?.standardizedFileURL.path
    }

    public static func volumeName(_ path: String) -> String {
        let url = URL(fileURLWithPath: LibraryBases.existingAncestor(path))
        let v = try? url.resourceValues(forKeys: [.volumeNameKey, .volumeIsInternalKey])
        if v?.volumeIsInternal == true && !path.hasPrefix("/Volumes/") { return "Your Mac's disk" }
        return v?.volumeName ?? "The disk"
    }

    public static func fullMessage(_ path: String) -> String {
        "\(volumeName(path)) is full. Hearthbox stopped writing to it; free some space and it carries on."
    }
}
