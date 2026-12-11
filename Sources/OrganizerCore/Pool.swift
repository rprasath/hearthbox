import Foundation

// MARK: Schema version 11

extension FileIndex {
    /// Version 11: the backup pool. Copies themselves are rows in `backups` (dest_root = the member's
    /// folder), so Backup, Restore and Protection keep working; members and retirement are new.
    func migrateToVersion11() throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS pool_members (
                drive_id TEXT PRIMARY KEY, physical_id TEXT NOT NULL, name TEXT NOT NULL, rel TEXT NOT NULL,
                state TEXT NOT NULL DEFAULT 'active', added REAL NOT NULL, mount_path TEXT NOT NULL DEFAULT '',
                read_errors INTEGER NOT NULL DEFAULT 0, smart TEXT, last_check REAL)
            """)
        // A pool copy whose file was deleted on purpose, and since when (its space is reused after 30 days).
        try db.execute("CREATE TABLE IF NOT EXISTS pool_retire (dest_path TEXT PRIMARY KEY, since REAL NOT NULL)")
    }
}

/// One drive in the backup pool.
public struct PoolMember: Identifiable, Hashable, Sendable {
    public enum State: String, Sendable, CaseIterable {
        /// Takes new copies.
        case active
        /// Being removed: its copies are made again elsewhere, then it leaves the pool.
        case draining
        /// Failed or lost: its copies no longer count and are rebuilt elsewhere.
        case failed
    }
    public var id: String { driveID }
    public let driveID: String
    public var physicalID: String
    public var name: String
    /// The pool folder on the drive, from the drive's top ("/Hearthbox Pool/Prasath's Mac").
    public var rel: String
    public var state: State
    public var added: Date
    /// Where the drive was last mounted ("/Volumes/Photos 1TB").
    public var mountPath: String
    public var readErrors: Int
    public var smart: String?
    public var lastCheck: Date?

    public init(driveID: String, physicalID: String, name: String, rel: String, state: State = .active, added: Date = Date(),
                mountPath: String = "", readErrors: Int = 0, smart: String? = nil, lastCheck: Date? = nil) {
        self.driveID = driveID; self.physicalID = physicalID; self.name = name; self.rel = rel; self.state = state
        self.added = added; self.mountPath = mountPath; self.readErrors = readErrors; self.smart = smart; self.lastCheck = lastCheck
    }

    /// The pool folder when the drive is mounted at `mount`.
    public func root(at mount: String) -> String { mount == "/" ? rel : mount + rel }
    public var lastRoot: String { root(at: mountPath) }
    public var isFailing: Bool { readErrors >= 5 || smart == "Failing" }
    /// Counts toward copies (failed and draining drives do not).
    public var counts: Bool { state == .active }
}

/// How many copies a file should have, on different physical drives (the library's drive is copy 1).
public enum CopyClass: String, Sendable, CaseIterable {
    /// Family photos, home videos, family documents: two copies, a third when there is spare room.
    case precious
    /// Other photos and documents: two copies.
    case normal
    /// Downloads and feature-length videos: one copy by default (two if you choose).
    case low
}

public struct PoolSettings: Codable, Equatable, Sendable {
    public var lowCopies = 1
    public var thirdCopyForPrecious = true
    /// Drives are filled to this fraction; above `rebalanceAt` whole folders move to emptier drives.
    public var fillLimit = 0.90
    public var rebalanceAt = 0.85
    /// Every copy is re-read about once a month (in daily slices).
    public var checkEveryDays = 30.0
    /// Copies for "Back up every file in my folders" and code projects (when those options are on).
    public var otherFilesCopies = 2
    /// Copies of files you deleted stay this long before their space is reused.
    public var retentionDays = 30.0
    /// A drive not seen for this long is shown as lost (it can then be replaced).
    public var lostAfterDays = 30.0
    /// Library files only in iCloud (Optimize Mac Storage) are downloaded to back them up: photos and
    /// videos above `iCloudMediaLimitMB` only when this is on.
    public var downloadLargeFromICloud = false
    public var iCloudMediaLimitMB = 100.0
    /// Size preview: amber when more than this would go into iCloud.
    public var iCloudWarnGB = 5.0
    public init() {}

    enum CodingKeys: String, CodingKey {
        case lowCopies, thirdCopyForPrecious, fillLimit, rebalanceAt, checkEveryDays, otherFilesCopies, retentionDays,
             lostAfterDays, downloadLargeFromICloud, iCloudMediaLimitMB, iCloudWarnGB
    }

    /// Settings saved by an older version keep their values; new ones take their defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PoolSettings()
        lowCopies = try c.decodeIfPresent(Int.self, forKey: .lowCopies) ?? d.lowCopies
        thirdCopyForPrecious = try c.decodeIfPresent(Bool.self, forKey: .thirdCopyForPrecious) ?? d.thirdCopyForPrecious
        fillLimit = try c.decodeIfPresent(Double.self, forKey: .fillLimit) ?? d.fillLimit
        rebalanceAt = try c.decodeIfPresent(Double.self, forKey: .rebalanceAt) ?? d.rebalanceAt
        checkEveryDays = try c.decodeIfPresent(Double.self, forKey: .checkEveryDays) ?? d.checkEveryDays
        otherFilesCopies = try c.decodeIfPresent(Int.self, forKey: .otherFilesCopies) ?? d.otherFilesCopies
        retentionDays = try c.decodeIfPresent(Double.self, forKey: .retentionDays) ?? d.retentionDays
        lostAfterDays = try c.decodeIfPresent(Double.self, forKey: .lostAfterDays) ?? d.lostAfterDays
        downloadLargeFromICloud = try c.decodeIfPresent(Bool.self, forKey: .downloadLargeFromICloud) ?? d.downloadLargeFromICloud
        iCloudMediaLimitMB = try c.decodeIfPresent(Double.self, forKey: .iCloudMediaLimitMB) ?? d.iCloudMediaLimitMB
        iCloudWarnGB = try c.decodeIfPresent(Double.self, forKey: .iCloudWarnGB) ?? d.iCloudWarnGB
    }
}

/// Where the pool stands: shown on Protection.
public struct PoolStatus: Equatable, Sendable {
    /// Copies still to make.
    public var waitingFiles = 0
    public var waitingBytes: Int64 = 0
    /// Copies that wait for a drive that is not plugged in.
    public var waitingForDrive = 0
    public var missingDrives: [String] = []
    /// Copies that fit nowhere: more space needed.
    public var shortFiles = 0
    public var shortBytes: Int64 = 0
    public var precious = 0
    /// Other files ("Back up every file" and code projects), from the last pass over them.
    public var otherFiles = 0
    public var otherFilesOneCopy = 0
    public init() {}
}

public enum PoolStore {
    public static let folderName = "Hearthbox Pool"

    public static func members(index: FileIndex) throws -> [PoolMember] {
        try index.db.query("SELECT * FROM pool_members ORDER BY added").map { r in
            PoolMember(driveID: r.string("drive_id") ?? "", physicalID: r.string("physical_id") ?? "", name: r.string("name") ?? "",
                       rel: r.string("rel") ?? "", state: PoolMember.State(rawValue: r.string("state") ?? "") ?? .active,
                       added: r.date("added") ?? Date(), mountPath: r.string("mount_path") ?? "",
                       readErrors: Int(r.int("read_errors") ?? 0), smart: r.string("smart"), lastCheck: r.date("last_check"))
        }
    }

    static func save(_ m: PoolMember, index: FileIndex) throws {
        try index.db.execute("""
            INSERT OR REPLACE INTO pool_members (drive_id, physical_id, name, rel, state, added, mount_path, read_errors, smart, last_check)
            VALUES (?,?,?,?,?,?,?,?,?,?)
            """, [m.driveID, m.physicalID, m.name, m.rel, m.state.rawValue, m.added, m.mountPath, m.readErrors, m.smart, m.lastCheck])
    }

    /// Adds the drive at `mountPath` to the pool: copies go to "Hearthbox Pool/<library name>" on it.
    /// A drive whose physical disk holds the library is refused (it would not be a second copy).
    @discardableResult
    public static func add(mountPath: String, libraryName: String, index: FileIndex, probe: VolumeProbing,
                           libraryPhysical: Set<String> = []) throws -> PoolMember {
        guard let f = probe.facts(for: mountPath) else { throw PoolError.notMounted }
        if libraryPhysical.contains(f.physicalID) { throw PoolError.sameDiskAsLibrary }
        if let old = try members(index: index).first(where: { $0.driveID == f.volumeUUID }) { return old }
        let safe = libraryName.replacingOccurrences(of: "/", with: "-")
        let m = PoolMember(driveID: f.volumeUUID, physicalID: f.physicalID, name: f.name, rel: "/\(folderName)/\(safe)",
                           mountPath: f.mountPath)
        try FileManager.default.createDirectory(atPath: m.root(at: f.mountPath), withIntermediateDirectories: true)
        // Which Mac's pool this drive is in: another Mac asks before writing to it.
        try? Data(MacID.current().utf8).write(to: URL(fileURLWithPath: f.mountPath + "/\(folderName)/" + ownerMarker))
        try save(m, index: index)
        try DriveStore.refresh(index: index, sources: [], libraryPath: nil, backups: [m.root(at: f.mountPath)], probe: probe)
        return m
    }

    public static let ownerMarker = ".hearthbox-mac"

    /// The Mac whose pool a mounted drive is in, from the marker on it (nil when none).
    public static func ownerMac(mountPath: String) -> String? {
        (try? String(contentsOfFile: mountPath + "/\(folderName)/" + ownerMarker, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The backup folders from before the pool become members, keeping their layout and copies.
    public static func migrateBackupFolders(_ paths: [String], index: FileIndex, probe: VolumeProbing) throws -> Int {
        var n = 0
        let existing = Set(try members(index: index).map(\.driveID))
        for p in paths {
            guard let f = probe.facts(for: p), !existing.contains(f.volumeUUID), !f.isInternal || f.physicalID.hasPrefix("cloud:") else { continue }
            let rel = f.mountPath.isEmpty || f.mountPath == "/" ? p : String(p.dropFirst(f.mountPath.count))
            try save(PoolMember(driveID: f.volumeUUID, physicalID: f.physicalID, name: f.name, rel: rel, mountPath: f.mountPath), index: index)
            n += 1
        }
        return n
    }

    public static func setState(_ driveID: String, _ state: PoolMember.State, index: FileIndex) throws {
        try index.db.execute("UPDATE pool_members SET state=? WHERE drive_id=?", [state.rawValue, driveID])
    }

    /// Replace a failed or lost drive: its copies stop counting and are rebuilt on the other drives
    /// (including `newMount`, which joins the pool).
    public static func replace(_ driveID: String, with newMount: String, libraryName: String, index: FileIndex,
                               probe: VolumeProbing, libraryPhysical: Set<String> = []) throws {
        try setState(driveID, .failed, index: index)
        try add(mountPath: newMount, libraryName: libraryName, index: index, probe: probe, libraryPhysical: libraryPhysical)
    }

    /// Takes a member out once nothing depends on it (its copies' rows are forgotten; files stay on the drive).
    static func forget(_ m: PoolMember, index: FileIndex) throws {
        try index.db.execute("DELETE FROM backups WHERE dest_root=?", [m.lastRoot])
        try index.db.execute("DELETE FROM pool_members WHERE drive_id=?", [m.driveID])
    }
}

public enum PoolError: Error, Equatable {
    case notMounted, sameDiskAsLibrary
}

/// Makes and keeps the pool's copies. Each `step` does a bounded amount of work so it can run as a
/// background job: copy what is missing, follow renames, retire deleted files after 30 days, move
/// folders off drives that are too full, and re-read a slice of copies to find and repair damage.
/// A copy is only ever removed when the file keeps at least as many copies on other drives.
public struct PoolEngine: Sendable {
    public let index: FileIndex
    public let probe: VolumeProbing
    public var settings: PoolSettings
    /// Library folders (source roots); `rootPhysical` says which physical drive each is on.
    public var roots: [String]
    public var rootPhysical: [String: String]
    /// Other copies Protection knows (backup folders not in the pool): dest_root → physical.
    public var otherCopyPhysical: [String: String]
    public var now: @Sendable () -> Date
    /// The 0.4 options, now in the pool: every other file in the folders, and code projects (no build output).
    public var allFiles = false
    public var codeProjects = false
    public var excludedPaths: Set<String> = []
    /// Library files only in iCloud are brought down for backup (see LibraryCloudFetch).
    public var cloudFetch: LibraryCloudFetch?

    public init(index: FileIndex, probe: VolumeProbing, roots: [String], rootPhysical: [String: String],
                otherCopyPhysical: [String: String] = [:], settings: PoolSettings = PoolSettings(), now: @escaping @Sendable () -> Date = Date.init) {
        self.index = index; self.probe = probe; self.roots = roots; self.rootPhysical = rootPhysical
        self.otherCopyPhysical = otherCopyPhysical; self.settings = settings; self.now = now
    }

    // MARK: Model

    struct LiveFile {
        let path: String, root: String, sha: String, size: Int64, kind: FileKind, group: String, cls: CopyClass
        let destRel: String
    }

    struct Copy { let path: String; let destRoot: String; let destPath: String; let sha: String; let verifiedAt: Date? }

    /// Mounted members with their current root and room.
    struct Slot {
        var member: PoolMember
        let root: String
        let capacity: Int64
        var free: Int64
        var used: Double { capacity == 0 ? 1 : 1 - Double(free) / Double(capacity) }
        func room(limit: Double) -> Int64 { free - Int64(Double(capacity) * (1 - limit)) }
    }

    func slots(_ members: [PoolMember]) throws -> [String: Slot] {
        var out: [String: Slot] = [:]
        let mounted = Dictionary(probe.mounted().map { ($0.volumeUUID, $0) }, uniquingKeysWith: { a, _ in a })
        for var m in members {
            let f: VolumeFacts?
            if m.physicalID.hasPrefix("cloud:") || m.mountPath == "/" {
                f = probe.facts(for: m.lastRoot)
            } else {
                f = mounted[m.driveID]
            }
            guard let f else { continue }
            if f.mountPath != m.mountPath, !f.mountPath.isEmpty {
                // Mounted under another name: keep the copies' rows pointing at the drive.
                try remount(m, to: f.mountPath)
                m.mountPath = f.mountPath
                try PoolStore.save(m, index: index)
            }
            try? FileManager.default.createDirectory(atPath: m.lastRoot, withIntermediateDirectories: true)
            out[m.driveID] = Slot(member: m, root: m.lastRoot, capacity: f.capacity, free: f.free)
        }
        return out
    }

    func remount(_ m: PoolMember, to mount: String) throws {
        let old = m.lastRoot, new = m.root(at: mount)
        try index.db.execute("""
            UPDATE backups SET dest_root=?, dest_path=? || substr(dest_path, ?) WHERE dest_root=?
            """, [new, new, old.unicodeScalars.count + 1, old])
        try index.db.execute("UPDATE drive_locations SET path=? WHERE path=?", [new, old])
    }

    func liveFiles() throws -> [LiveFile] {
        let names = BackupEngine.destinationNames(for: roots)
        let family = Set(try index.db.query("SELECT DISTINCT f.path FROM faces f JOIN face_people p ON p.face_id = f.face_id").compactMap { $0.string("path") })
        let familyDocs = Set(try index.db.query("SELECT path FROM doc_analysis WHERE person_id IS NOT NULL").compactMap { $0.string("path") })
        let durations = (try? index.durations()) ?? [:]
        var out: [LiveFile] = []
        for root in roots {
            for f in try index.files(root: root) where !f.sha256.isEmpty && !f.inCloud {
                let inDownloads = f.path.contains("/Downloads/")
                let cls: CopyClass
                switch f.kind {
                case .photo: cls = inDownloads ? .low : (family.contains(f.path) ? .precious : .normal)
                case .video: cls = inDownloads || (durations[f.path] ?? 0) >= 3600 ? .low : .precious
                case .document: cls = inDownloads ? .low : (familyDocs.contains(f.path) ? .precious : .normal)
                default: cls = .normal
                }
                let folder = names[root] ?? (root as NSString).lastPathComponent
                out.append(LiveFile(path: f.path, root: root, sha: f.sha256, size: f.size, kind: f.kind,
                                    group: (f.path as NSString).deletingLastPathComponent, cls: cls,
                                    destRel: "/" + folder + "/" + f.relativePath))
            }
        }
        return out
    }

    func copies(_ members: [PoolMember]) throws -> [Copy] {
        let roots = Set(members.map(\.lastRoot))
        return try index.db.query("SELECT path, dest_root, dest_path, sha256, verified_at FROM backups").compactMap { r in
            guard let d = r.string("dest_root"), roots.contains(d), let p = r.string("path"), let dp = r.string("dest_path"),
                  let s = r.string("sha256") else { return nil }
            return Copy(path: p, destRoot: d, destPath: dp, sha: s, verifiedAt: r.date("verified_at"))
        }
    }

    func want(_ c: CopyClass) -> Int {
        switch c {
        case .precious, .normal: return 2
        case .low: return settings.lowCopies
        }
    }

    /// sha → physical drives holding it (library, counting pool members, other backups).
    func holders(_ files: [LiveFile], _ copies: [Copy], _ members: [PoolMember]) throws -> [String: Set<String>] {
        var out: [String: Set<String>] = [:]
        for f in files { out[f.sha, default: []].insert(rootPhysical[f.root] ?? "root:" + f.root) }
        let byRoot = Dictionary(members.map { ($0.lastRoot, $0) }, uniquingKeysWith: { a, _ in a })
        for c in copies { if let m = byRoot[c.destRoot], m.counts { out[c.sha, default: []].insert(m.physicalID) } }
        // Files already on a pool drive (its old folders) are copies there too: nothing is copied twice.
        for a in try adoptedCopies(members.filter(\.counts)) { out[a.sha, default: []].insert(a.physicalID) }
        for r in try index.db.query("SELECT dest_root, sha256 FROM backups") {
            if let d = r.string("dest_root"), let p = otherCopyPhysical[d], byRoot[d] == nil, let s = r.string("sha256") {
                out[s, default: []].insert(p)
            }
        }
        return out
    }

    /// Checked pool copies per content, by separate physical drive (the library is not counted; pool
    /// drives are never on the library's disk). With the library copy, 1 here makes the two copies
    /// "Safe to clear" needs.
    public func verifiedPoolCopies() throws -> [String: Int] {
        let members = try PoolStore.members(index: index).filter(\.counts)
        let byRoot = Dictionary(members.map { ($0.lastRoot, $0.physicalID) }, uniquingKeysWith: { a, _ in a })
        var out: [String: Set<String>] = [:]
        for c in try copies(members) where c.verifiedAt != nil {
            if let p = byRoot[c.destRoot] { out[c.sha, default: []].insert(p) }
        }
        for a in try adoptedCopies(members) { out[a.sha, default: []].insert(a.physicalID) }
        return out.mapValues(\.count)
    }

    /// A file already on a pool drive, outside its pool folder (the drive's old folders, scanned as
    /// one of your folders), counted as a checked copy of the same content. Its fingerprint (SHA-256)
    /// is the index's, made once in the background and redone when the file changes.
    public struct AdoptedCopy: Equatable, Sendable {
        public let path: String
        public let sha: String
        public let physicalID: String
    }

    public func adoptedCopies(_ members: [PoolMember]? = nil) throws -> [AdoptedCopy] {
        let members = try members ?? PoolStore.members(index: index).filter(\.counts)
        var out: [AdoptedCopy] = []
        for m in members where m.mountPath != "/" && !m.mountPath.isEmpty && !m.physicalID.hasPrefix("cloud:") {
            let prefix = m.mountPath + "/"
            let rows = try index.db.query("""
                SELECT path, sha256 FROM files WHERE sha256 != '' AND cloud = 0 AND substr(path, 1, ?) = ?
                """, [prefix.unicodeScalars.count, prefix])
            for r in rows {
                guard let p = r.string("path"), let s = r.string("sha256"), !p.hasPrefix(m.lastRoot + "/") else { continue }
                out.append(AdoptedCopy(path: p, sha: s, physicalID: m.physicalID))
            }
        }
        return out
    }

    // MARK: Plan

    public struct Placement: Equatable, Sendable {
        public let path: String
        public let sha: String
        public let size: Int64
        public let driveID: String
        public let destPath: String
    }

    struct Plan { var placements: [Placement] = []; var status = PoolStatus() }

    /// What to copy where. Folders stay together on one drive when one has room; a folder already
    /// started on a drive continues there.
    func plan(files: [LiveFile], copies: [Copy], members: [PoolMember], slots: [String: Slot]) throws -> Plan {
        var plan = Plan()
        var holders = try self.holders(files, copies, members)
        var room = slots.mapValues { $0.room(limit: settings.fillLimit) }
        let active = members.filter { $0.state == .active }
        // Where each folder already has copies (by drive), to keep it together.
        var groupHome: [String: [String: Int]] = [:]
        let byRoot = Dictionary(members.map { ($0.lastRoot, $0) }, uniquingKeysWith: { a, _ in a })
        let pathGroup = Dictionary(files.map { ($0.path, $0.group) }, uniquingKeysWith: { a, _ in a })
        for c in copies { if let m = byRoot[c.destRoot], let g = pathGroup[c.path] { groupHome[g, default: [:]][m.driveID, default: 0] += 1 } }

        let missingActive = active.filter { slots[$0.driveID] == nil }
        plan.status.missingDrives = missingActive.map(\.name)

        func needs(_ f: LiveFile, extra: Bool) -> Bool {
            (holders[f.sha]?.count ?? 0) < want(f.cls) + (extra ? 1 : 0)
        }
        var seenSha = Set<String>()
        // Precious first, then normal, then low; within a class, oldest-placed folders first (stable order).
        let order: [CopyClass] = [.precious, .normal, .low]
        let groups = Dictionary(grouping: files, by: \.group)
        for pass in 0..<2 {   // pass 1: the third copy of precious files, only with spare room
            if pass == 1 && !settings.thirdCopyForPrecious { break }
            for cls in order {
                if pass == 1 && cls != .precious { continue }
                for g in groups.keys.sorted() {
                    let members = groups[g]!.filter { $0.cls == cls && needs($0, extra: pass == 1) }
                    guard !members.isEmpty else { continue }
                    let bytes = members.reduce(Int64(0)) { $0 + $1.size }
                    // Drives that can take this folder: active, mounted, not already holding it.
                    func eligible(_ f: LiveFile) -> [Slot] {
                        let have = holders[f.sha] ?? []
                        return active.compactMap { slots[$0.driveID] }.filter { !have.contains($0.member.physicalID) }
                    }
                    let candidates = eligible(members[0])
                    let sticky = (groupHome[g] ?? [:]).sorted { $0.value > $1.value }.map(\.key)
                    let spare: (Slot) -> Bool = { pass == 0 || Double(room[$0.member.driveID] ?? 0) > Double($0.capacity) * 0.2 }
                    let whole = (sticky.compactMap { id in candidates.first { $0.member.driveID == id } } +
                                 candidates.sorted { (room[$0.member.driveID] ?? 0) > (room[$1.member.driveID] ?? 0) })
                        .first { (room[$0.member.driveID] ?? 0) >= bytes && spare($0) }
                    for f in members {
                        if seenSha.contains(f.sha + "#\(pass)") && !needs(f, extra: pass == 1) { continue }
                        let target = whole.flatMap { w in eligible(f).contains { $0.member.driveID == w.member.driveID } ? w : nil }
                            ?? eligible(f).filter { (room[$0.member.driveID] ?? 0) >= f.size && spare($0) }
                                .max { (room[$0.member.driveID] ?? 0) < (room[$1.member.driveID] ?? 0) }
                        guard let t = target else {
                            if pass == 0 {
                                // Would a drive that is not plugged in take it? Then it waits; otherwise space is short.
                                if !missingActive.filter({ !(holders[f.sha] ?? []).contains($0.physicalID) }).isEmpty {
                                    plan.status.waitingForDrive += 1
                                } else {
                                    plan.status.shortFiles += 1
                                    plan.status.shortBytes += f.size
                                }
                                if f.cls == .precious { plan.status.precious += 1 }
                            }
                            continue
                        }
                        room[t.member.driveID, default: 0] -= f.size
                        holders[f.sha, default: []].insert(t.member.physicalID)
                        seenSha.insert(f.sha + "#\(pass)")
                        plan.placements.append(Placement(path: f.path, sha: f.sha, size: f.size, driveID: t.member.driveID,
                                                         destPath: t.root + f.destRel))
                        if pass == 0 { plan.status.waitingFiles += 1; plan.status.waitingBytes += f.size }
                    }
                }
            }
        }
        return plan
    }

    // MARK: Step

    public struct StepReport: Equatable, Sendable {
        public var copied = 0
        public var relocated = 0
        public var retired = 0
        public var moved = 0
        public var verified = 0
        public var repaired = 0
        public var otherCopied = 0
        /// Library files brought down from iCloud for backup, and those still only in iCloud.
        public var cloudArrived = 0
        public var cloudWaiting = 0
        public var failed: [String] = []
        public var drained: [String] = []
        public var status = PoolStatus()
        public var didWork: Bool { copied + relocated + retired + moved + repaired > 0 || !drained.isEmpty }
        public init() {}
    }

    /// One pool writer at a time (Back Up Now and the background job never copy side by side).
    static let writer = NSLock()

    /// One round of pool work, at most `limit` copies. `otherFiles`: also walk the folders for files
    /// Hearthbox does not track (when Back up every file or code projects is on): slower, so not every round.
    @discardableResult
    public func step(limit: Int = 50, verifyLimit: Int = 50, otherFiles: Bool = false, isCancelled: @Sendable () -> Bool = { false }) throws -> StepReport {
        var rep = StepReport()
        guard Self.writer.try() else { return rep }
        defer { Self.writer.unlock() }
        var members = try PoolStore.members(index: index)
        guard !members.isEmpty else { return rep }
        if let cf = cloudFetch, let r = try? cf.step() { rep.cloudArrived = r.arrived; rep.cloudWaiting = r.waiting }
        let slots = try self.slots(members)
        members = try PoolStore.members(index: index)
        let files = try liveFiles()
        var copies = try self.copies(members)
        let livePaths = Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let liveBySha = Dictionary(grouping: files, by: \.sha)

        // 1. Follow renames: a copy whose file moved is renamed on the drive instead of copied again.
        var copyKeys = Set(copies.map { $0.path + "\u{0}" + $0.destRoot })
        for c in copies where livePaths[c.path] == nil {
            guard let slot = slots.first(where: { $0.value.root == c.destRoot })?.value,
                  let target = liveBySha[c.sha]?.first(where: { !copyKeys.contains($0.path + "\u{0}" + c.destRoot) }) else { continue }
            let dest = slot.root + target.destRel
            if FileManager.default.fileExists(atPath: c.destPath), !FileManager.default.fileExists(atPath: dest) {
                try? FileManager.default.createDirectory(atPath: (dest as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                if (try? FileManager.default.moveItem(atPath: c.destPath, toPath: dest)) != nil {
                    try index.db.execute("DELETE FROM backups WHERE path=? AND dest_root=?", [c.path, c.destRoot])
                    try record(path: target.path, destRoot: c.destRoot, destPath: dest, sha: c.sha, verified: c.verifiedAt ?? now())
                    copyKeys.insert(target.path + "\u{0}" + c.destRoot)
                    rep.relocated += 1
                }
            }
        }
        copies = try self.copies(members)

        // 2. Files deleted on purpose: their copies stay `retentionDays`, then the space is reused.
        let liveShas = Set(files.map(\.sha))
        for c in copies where livePaths[c.path] == nil {
            if liveShas.contains(c.sha) { continue }   // the content still exists in the library
            let since = try index.db.query("SELECT since FROM pool_retire WHERE dest_path=?", [c.destPath]).first?.date("since")
            if let since {
                if now().timeIntervalSince(since) > settings.retentionDays * 86400, slots.values.contains(where: { $0.root == c.destRoot }) {
                    try? FileManager.default.removeItem(atPath: c.destPath)
                    try index.db.execute("DELETE FROM backups WHERE path=? AND dest_root=?", [c.path, c.destRoot])
                    try index.db.execute("DELETE FROM pool_retire WHERE dest_path=?", [c.destPath])
                    rep.retired += 1
                }
            } else {
                try index.db.execute("INSERT OR IGNORE INTO pool_retire (dest_path, since) VALUES (?,?)", [c.destPath, now()])
            }
        }
        copies = try self.copies(members)

        // 3. Copy what is missing.
        let plan = try self.plan(files: files, copies: copies, members: members, slots: slots)
        rep.status = plan.status
        for p in plan.placements.prefix(limit) {
            if isCancelled() { break }
            guard let slot = slots[p.driveID] else { continue }
            if try copyIn(sha: p.sha, path: p.path, destRoot: slot.root, destPath: p.destPath, files: liveBySha, copies: copies, slots: slots) {
                rep.copied += 1
                rep.status.waitingFiles -= 1
                rep.status.waitingBytes -= p.size
            } else {
                rep.failed.append(p.path)
            }
        }
        copies = try self.copies(members)

        // 3b. Other files and code projects, once the tracked files are placed.
        if otherFiles, allFiles || codeProjects, plan.placements.count <= limit, !isCancelled() {
            let r = try placeOtherFiles(livePaths: Set(livePaths.keys), slots: slots, limit: max(0, limit - rep.copied), isCancelled: isCancelled)
            rep.copied += r.copied
            rep.otherCopied = r.copied
            rep.status.otherFiles = r.total
            rep.status.otherFilesOneCopy = r.oneCopy
        }

        // 4. Drives that are too full: move whole folders to emptier drives (only when nothing waits).
        if plan.placements.isEmpty, !isCancelled() {
            rep.moved = try rebalance(files: files, copies: copies, members: members, limit: limit)
            if rep.moved > 0 { copies = try self.copies(members) }
        }

        // 5. Drives being removed: once everything on them has its copies elsewhere, they leave the pool.
        if plan.placements.isEmpty {
            let holders = try self.holders(files, copies, members)
            for m in members where m.state != .active {
                let mine = copies.filter { $0.destRoot == m.lastRoot }
                let covered = mine.allSatisfy { c in
                    guard let f = livePaths[c.path] ?? liveBySha[c.sha]?.first else { return true }
                    return (holders[c.sha]?.count ?? 0) >= want(f.cls)
                }
                if covered { try PoolStore.forget(m, index: index); rep.drained.append(m.name) }
            }
        }

        // 6. Check a slice of copies (each about once a month) and repair damage from a good copy.
        let due = now().addingTimeInterval(-settings.checkEveryDays * 86400)
        var checked = 0
        for c in copies.sorted(by: { ($0.verifiedAt ?? .distantPast) < ($1.verifiedAt ?? .distantPast) }) {
            if checked >= verifyLimit || isCancelled() { break }
            guard (c.verifiedAt ?? .distantPast) < due, let slot = slots.values.first(where: { $0.root == c.destRoot }) else { continue }
            checked += 1
            if (try? Fingerprint.sha256(of: URL(fileURLWithPath: c.destPath))) == c.sha {
                try index.db.execute("UPDATE backups SET verified_at=? WHERE path=? AND dest_root=?", [now(), c.path, c.destRoot])
                rep.verified += 1
            } else {
                try index.db.execute("UPDATE pool_members SET read_errors = read_errors + 1 WHERE drive_id=?", [slot.member.driveID])
                try? FileManager.default.removeItem(atPath: c.destPath)
                try index.db.execute("DELETE FROM backups WHERE path=? AND dest_root=?", [c.path, c.destRoot])
                if try copyIn(sha: c.sha, path: c.path, destRoot: c.destRoot, destPath: c.destPath, files: liveBySha,
                              copies: copies.filter { $0.destPath != c.destPath }, slots: slots) {
                    rep.repaired += 1
                }
            }
        }
        for s in slots.values {
            try index.db.execute("UPDATE pool_members SET last_check=? WHERE drive_id=?", [now(), s.member.driveID])
        }
        if rep.didWork { try writeManifests(slots: slots) }
        return rep
    }

    /// Status only (no copying): for Protection.
    public func status() throws -> PoolStatus {
        let members = try PoolStore.members(index: index)
        guard !members.isEmpty else { return PoolStatus() }
        let slots = try self.slots(members)
        return try plan(files: liveFiles(), copies: copies(members), members: members, slots: slots).status
    }

    /// Files Hearthbox does not index (and code projects without build output) get pool copies like
    /// the rest: the folder stays together, each copy is checked, a changed file keeps its old copy as a version.
    func placeOtherFiles(livePaths: Set<String>, slots: [String: Slot], limit: Int,
                         isCancelled: @Sendable () -> Bool) throws -> (copied: Int, total: Int, oneCopy: Int) {
        let names = BackupEngine.destinationNames(for: roots)
        let list = withoutActuallyEscaping(isCancelled) { stop in
            BackupEngine.otherFiles(roots: roots, indexed: livePaths, excludedPaths: excludedPaths, codeProjects: codeProjects,
                                    isCancelled: { stop() })
        }
            .filter { allFiles || $0.inProject }
        let active = slots.values.filter { $0.member.state == .active }
        var room = Dictionary(active.map { ($0.member.driveID, $0.room(limit: settings.fillLimit)) }, uniquingKeysWith: { a, _ in a })
        // What is already in the pool, by original path.
        var have: [String: [(root: String, size: Int64, modified: Double)]] = [:]
        let activeRoots = Set(active.map(\.root))
        for r in try index.db.query("SELECT path, dest_root, size, modified FROM backup_extras") {
            guard let p = r.string("path"), let d = r.string("dest_root"), activeRoots.contains(d) else { continue }
            have[p, default: []].append((d, r.int("size") ?? 0, r.double("modified") ?? 0))
        }
        var groupHome: [String: String] = [:]
        for (p, hs) in have { if let h = hs.first { groupHome[(p as NSString).deletingLastPathComponent] = h.root } }
        var copied = 0, oneCopy = 0
        for f in list {
            let mod: Double = f.modified.timeIntervalSince1970
            let current = (have[f.path] ?? []).filter { (h: (root: String, size: Int64, modified: Double)) -> Bool in
                h.size == f.size && abs(h.modified - mod) < 1
            }
            let physicalHave = Set(current.compactMap { c in active.first { $0.root == c.root }?.member.physicalID })
                .union([rootPhysical[f.root] ?? "root:" + f.root])
            if physicalHave.count >= settings.otherFilesCopies { continue }
            if copied >= limit || isCancelled() { oneCopy += 1; continue }
            let folder = (f.path as NSString).deletingLastPathComponent
            let candidates = active.filter { !physicalHave.contains($0.member.physicalID) && (room[$0.member.driveID] ?? 0) >= f.size }
            guard let target = candidates.first(where: { $0.root == groupHome[folder] })
                    ?? candidates.max(by: { (room[$0.member.driveID] ?? 0) < (room[$1.member.driveID] ?? 0) }) else { oneCopy += 1; continue }
            let rel = "/" + (names[f.root] ?? (f.root as NSString).lastPathComponent) + "/" + String(f.path.dropFirst(f.root.count + 1))
            let dest = target.root + rel
            do {
                let sha = try Fingerprint.sha256(of: URL(fileURLWithPath: f.path))
                try FileManager.default.createDirectory(atPath: (dest as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try BackupEngine(index: index).copyVerified(from: f.path, to: dest, expectedSha: sha, destRoot: target.root)
                try index.db.execute("INSERT OR REPLACE INTO backup_extras (path, dest_root, dest_path, size, modified, sha256, copied_at) VALUES (?,?,?,?,?,?,?)",
                                     [f.path, target.root, dest, f.size, f.modified.timeIntervalSince1970, sha, now()])
                room[target.member.driveID, default: 0] -= f.size
                groupHome[folder] = target.root
                copied += 1
            } catch {
                oneCopy += 1
            }
        }
        return (copied, list.count, oneCopy)
    }

    /// Copies `sha` to `destPath` from the library file, or from another verified copy, and checks it.
    func copyIn(sha: String, path: String, destRoot: String, destPath: String, files: [String: [LiveFile]],
                copies: [Copy], slots: [String: Slot]) throws -> Bool {
        let fm = FileManager.default
        var sources = (files[sha] ?? []).map(\.path)
        let mountedRoots = Set(slots.values.map(\.root))
        sources += copies.filter { $0.sha == sha && $0.destPath != destPath && mountedRoots.contains($0.destRoot) }.map(\.destPath)
        for src in sources where fm.fileExists(atPath: src) {
            do {
                try fm.createDirectory(atPath: (destPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try BackupEngine(index: index).copyVerified(from: src, to: destPath, expectedSha: sha, destRoot: destRoot)
                try record(path: path, destRoot: destRoot, destPath: destPath, sha: sha, verified: now())
                return true
            } catch {
                continue
            }
        }
        return false
    }

    func record(path: String, destRoot: String, destPath: String, sha: String, verified: Date) throws {
        try index.db.execute("""
            INSERT OR REPLACE INTO backups (path, dest_root, dest_path, sha256, copied_at, verified_at) VALUES (?,?,?,?,?,?)
            """, [path, destRoot, destPath, sha, now(), verified])
    }

    /// Moves whole folders from drives above `rebalanceAt` to the emptiest drive that can take them:
    /// copy and verify first, then remove from the full drive. Returns files moved.
    func rebalance(files: [LiveFile], copies: [Copy], members: [PoolMember], limit: Int) throws -> Int {
        var slots = try self.slots(members)
        let full = slots.values.filter { $0.member.state == .active && $0.used > settings.rebalanceAt }.sorted { $0.used > $1.used }
        guard let from = full.first else { return 0 }
        let liveBySha = Dictionary(grouping: files, by: \.sha)
        let pathGroup = Dictionary(files.map { ($0.path, $0.group) }, uniquingKeysWith: { a, _ in a })
        var holders = try self.holders(files, copies, members)
        // Oldest, largest folders on the full drive first.
        let onDrive = copies.filter { $0.destRoot == from.root }
        let byGroup = Dictionary(grouping: onDrive) { pathGroup[$0.path] ?? ($0.destPath as NSString).deletingLastPathComponent }
        let groups = byGroup.sorted { a, b in
            let sa = a.value.reduce(Int64(0)) { $0 + (liveBySha[$1.sha]?.first?.size ?? 0) }
            let sb = b.value.reduce(Int64(0)) { $0 + (liveBySha[$1.sha]?.first?.size ?? 0) }
            return sa == sb ? a.key < b.key : sa > sb
        }
        var moved = 0
        for (_, list) in groups {
            if moved >= limit { break }
            let bytes = list.reduce(Int64(0)) { $0 + (liveBySha[$1.sha]?.first?.size ?? 0) }
            let shas = Set(list.map(\.sha))
            guard let to = slots.values.filter({ s in
                s.member.state == .active && s.member.driveID != from.member.driveID && s.used < settings.rebalanceAt
                    && s.room(limit: settings.rebalanceAt) >= bytes
                    && shas.allSatisfy { !(holders[$0] ?? []).contains(s.member.physicalID) }
            }).min(by: { $0.used < $1.used }) else { continue }
            for c in list {
                guard let f = liveBySha[c.sha]?.first else { continue }
                let dest = to.root + f.destRel
                // Copy and verify on the new drive first; remove from the full drive only after that.
                guard try copyIn(sha: c.sha, path: c.path, destRoot: to.root, destPath: dest, files: liveBySha, copies: copies, slots: slots)
                else { continue }
                holders[c.sha, default: []].insert(to.member.physicalID)
                try removeCopy(c, holders: holders, files: liveBySha, members: members)
                moved += 1
            }
            slots = try self.slots(members)
        }
        return moved
    }

    /// Removes a pool copy only if the file keeps at least two copies (or as many as it should have) without it.
    func removeCopy(_ c: Copy, holders: [String: Set<String>], files: [String: [LiveFile]], members: [PoolMember]) throws {
        guard let m = members.first(where: { $0.lastRoot == c.destRoot }) else { return }
        var without = holders[c.sha] ?? []
        // Another counting copy on the same physical drive keeps it there.
        let samePhysicalElsewhere = members.contains { $0.physicalID == m.physicalID && $0.driveID != m.driveID && $0.counts }
        if !samePhysicalElsewhere { without.remove(m.physicalID) }
        let need = files[c.sha].map { $0.map { want($0.cls) }.max() ?? 2 } ?? 2
        guard without.count >= max(1, need) else { return }
        try FileManager.default.removeItem(atPath: c.destPath)
        try index.db.execute("DELETE FROM backups WHERE path=? AND dest_root=?", [c.path, c.destRoot])
    }

    // MARK: Manifest

    /// A readable list on each drive (manifest.json and index.html) so any Mac can find files without Hearthbox.
    func writeManifests(slots: [String: Slot]) throws {
        for s in slots.values {
            let rows = try index.db.query("SELECT path, dest_path, sha256, copied_at FROM backups WHERE dest_root=? ORDER BY dest_path", [s.root])
            let items: [[String: Any]] = rows.compactMap { r in
                guard let d = r.string("dest_path"), d.hasPrefix(s.root + "/") else { return nil }
                return ["file": String(d.dropFirst(s.root.count + 1)), "original": r.string("path") ?? "", "sha256": r.string("sha256") ?? "",
                        "copied": ISO8601DateFormatter().string(from: r.date("copied_at") ?? Date())]
            }
            let json: [String: Any] = ["hearthboxPool": 1, "drive": s.member.name, "written": ISO8601DateFormatter().string(from: now()), "files": items]
            let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: URL(fileURLWithPath: s.root + "/manifest.json"), options: .atomic)
            try PoolManifest.html(drive: s.member.name, items: items.map { ($0["file"] as? String ?? "", $0["original"] as? String ?? "") }, written: now())
                .write(toFile: s.root + "/index.html", atomically: true, encoding: .utf8)
        }
    }
}

public enum PoolManifest {
    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Folders with their files, each a link that opens the file from the drive.
    public static func html(drive: String, items: [(file: String, original: String)], written: Date) -> String {
        let byFolder = Dictionary(grouping: items) { ($0.file as NSString).deletingLastPathComponent }
        var body = ""
        for folder in byFolder.keys.sorted() {
            body += "<h2>\(esc(folder.isEmpty ? "/" : folder))</h2><ul>"
            for it in byFolder[folder]!.sorted(by: { $0.file < $1.file }) {
                let href = it.file.split(separator: "/").map { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }.joined(separator: "/")
                body += "<li><a href=\"\(href)\">\(esc((it.file as NSString).lastPathComponent))</a> <small>from \(esc(it.original))</small></li>"
            }
            body += "</ul>"
        }
        return """
            <!DOCTYPE html><html><head><meta charset="utf-8"><title>Hearthbox Pool: \(esc(drive))</title>
            <style>body{font:14px -apple-system,sans-serif;margin:2em;max-width:60em}h2{font-size:15px;margin-top:1.5em}small{color:#888}</style>
            </head><body><h1>Hearthbox Pool on \(esc(drive))</h1>
            <p>\(items.count) files, written \(esc(written.formatted(date: .abbreviated, time: .shortened))). These are plain copies: open them without Hearthbox.</p>
            \(body)</body></html>
            """
    }
}
