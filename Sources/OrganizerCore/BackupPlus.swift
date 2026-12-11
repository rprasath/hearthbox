import Foundation

// MARK: Schema (version 8, with important dates)

extension FileIndex {
    func migrateBackupPlus() throws {
        // Files outside the indexed kinds, backed up when "Back up every file" is on.
        try db.execute("""
            CREATE TABLE IF NOT EXISTS backup_extras (
                path TEXT NOT NULL, dest_root TEXT NOT NULL, dest_path TEXT NOT NULL, size INTEGER NOT NULL,
                modified REAL NOT NULL, sha256 TEXT NOT NULL, copied_at REAL NOT NULL, PRIMARY KEY (path, dest_root))
            """)
        // What a journal row did: 'move' (default) or 'restore' (a copy from the backup; Undo puts it in the Trash).
        try addColumnIfMissing("moves", "op", "TEXT NOT NULL DEFAULT 'move'")
    }
}

// MARK: Versions

/// How many old versions to keep: one a day for `days`, one a week for `weeks`, one a month for `months`.
public struct VersionPolicy: Codable, Equatable, Sendable {
    public var days = 7
    public var weeks = 8
    public var months = 12
    public init(days: Int = 7, weeks: Int = 8, months: Int = 12) { self.days = days; self.weeks = weeks; self.months = months }

    /// Which of the dates to keep (indices). The newest version in each day / week / month bucket is kept.
    public func keep(_ dates: [Date], now: Date = Date(), calendar: Calendar = .current) -> Set<Int> {
        let order = dates.indices.sorted { dates[$0] > dates[$1] }
        var buckets = Set<String>()
        var out = Set<Int>()
        let today = calendar.startOfDay(for: now)
        for i in order {
            let d = dates[i]
            let ageDays = calendar.dateComponents([.day], from: calendar.startOfDay(for: d), to: today).day ?? 0
            let ageMonths = calendar.dateComponents([.month], from: d, to: now).month ?? 0
            let bucket: String
            if ageDays < days {
                let c = calendar.dateComponents([.year, .month, .day], from: d)
                bucket = "d\(c.year!)-\(c.month!)-\(c.day!)"
            } else if ageDays < weeks * 7 {
                let c = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: d)
                bucket = "w\(c.yearForWeekOfYear!)-\(c.weekOfYear!)"
            } else if ageMonths < months {
                let c = calendar.dateComponents([.year, .month], from: d)
                bucket = "m\(c.year!)-\(c.month!)"
            } else {
                continue
            }
            if buckets.insert(bucket).inserted { out.insert(i) }
        }
        return out
    }
}

/// Earlier copies of changed files, kept on the backup drive in `.Hearthbox Versions/<date time>/`
/// with the same folders as the backup, instead of "name (2)" next to the file.
public enum BackupVersions {
    public static let folderName = ".Hearthbox Versions"
    static let migratedMarker = ".numbered-copies-moved"

    static func stamp(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmmss"
        return f.string(from: d)
    }

    static func date(fromStamp s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmmss"
        return f.date(from: s)
    }

    public static func root(_ destRoot: String) -> String { (destRoot as NSString).appendingPathComponent(folderName) }

    static func relative(_ path: String, to root: String) -> String? {
        path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : nil
    }

    /// Moves the backup copy at `dest` into the versions area, stamped with `at`. Never overwrites.
    @discardableResult
    public static func keepPrevious(_ dest: String, destRoot: String, at: Date = Date()) throws -> String? {
        guard let rel = relative(dest, to: destRoot) else { return nil }
        let target = FileMover.freePath(((root(destRoot) as NSString).appendingPathComponent(stamp(at)) as NSString).appendingPathComponent(rel))
        try FileManager.default.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.moveItem(atPath: dest, toPath: target)
        return target
    }

    public struct Version: Identifiable, Hashable, Sendable {
        public var id: String { path }
        public let date: Date
        public let path: String
        public let size: Int64
    }

    /// Earlier versions of the backup copy at `dest`, newest first.
    public static func versions(of dest: String, destRoot: String) -> [Version] {
        guard let rel = relative(dest, to: destRoot) else { return [] }
        let fm = FileManager.default
        let vr = root(destRoot)
        return ((try? fm.contentsOfDirectory(atPath: vr)) ?? []).compactMap { s -> Version? in
            guard let d = date(fromStamp: s) else { return nil }
            let p = ((vr as NSString).appendingPathComponent(s) as NSString).appendingPathComponent(rel)
            guard let a = try? fm.attributesOfItem(atPath: p) else { return nil }
            return Version(date: d, path: p, size: (a[.size] as? NSNumber)?.int64Value ?? 0)
        }.sorted { $0.date > $1.date }
    }

    /// Removes versions the policy no longer keeps, per file, and empty folders. Returns files removed.
    @discardableResult
    public static func prune(destRoot: String, policy: VersionPolicy, now: Date = Date(), calendar: Calendar = .current) throws -> Int {
        let fm = FileManager.default
        let vr = root(destRoot)
        var byFile: [String: [(Date, String)]] = [:]
        let stamps = ((try? fm.contentsOfDirectory(atPath: vr)) ?? []).compactMap { s in date(fromStamp: s).map { (s, $0) } }
        for (s, d) in stamps {
            let base = (vr as NSString).appendingPathComponent(s)
            guard let e = fm.enumerator(atPath: base) else { continue }
            while let rel = e.nextObject() as? String {
                var isDir: ObjCBool = false
                let p = (base as NSString).appendingPathComponent(rel)
                if fm.fileExists(atPath: p, isDirectory: &isDir), !isDir.boolValue {
                    byFile[rel, default: []].append((d, p))
                }
            }
        }
        var removed = 0
        for (_, versions) in byFile {
            let keep = policy.keep(versions.map(\.0), now: now, calendar: calendar)
            for (i, v) in versions.enumerated() where !keep.contains(i) {
                try fm.removeItem(atPath: v.1)
                removed += 1
            }
        }
        // Empty folders left behind.
        for (s, _) in stamps { removeEmptyFolders((vr as NSString).appendingPathComponent(s)) }
        return removed
    }

    static func removeEmptyFolders(_ path: String) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return }
        for c in (try? fm.contentsOfDirectory(atPath: path)) ?? [] { removeEmptyFolders((path as NSString).appendingPathComponent(c)) }
        let left = ((try? fm.contentsOfDirectory(atPath: path)) ?? []).filter { $0 != ".DS_Store" }
        if left.isEmpty { try? fm.removeItem(atPath: path) }
    }

    /// Older Hearthbox versions kept a changed file's previous copy as "name (2).ext" next to it.
    /// Moves those into the versions area, but only when it is clearly such a copy: "name.ext"
    /// is next to it and is a tracked backup copy, and "name (2).ext" itself is not a backup of
    /// any file (a file really called "name (2)" stays). Runs once per drive. Returns files moved.
    @discardableResult
    public static func moveNumberedCopies(destRoot: String, trackedDestPaths: Set<String>, now: Date = Date()) throws -> Int {
        let fm = FileManager.default
        let marker = (root(destRoot) as NSString).appendingPathComponent(migratedMarker)
        guard !fm.fileExists(atPath: marker) else { return 0 }
        let re = try NSRegularExpression(pattern: "^(.*) \\((\\d+)\\)(\\.[^./]+)?$")
        var moved = 0
        if let e = fm.enumerator(atPath: destRoot) {
            while let rel = e.nextObject() as? String {
                let name = (rel as NSString).lastPathComponent
                if name.hasPrefix(".") { e.skipDescendants(); continue }
                let p = (destRoot as NSString).appendingPathComponent(rel)
                guard !trackedDestPaths.contains(p),
                      let m = re.firstMatch(in: name, range: NSRange(location: 0, length: (name as NSString).length)) else { continue }
                let ns = name as NSString
                let base = ns.substring(with: m.range(at: 1)) + (m.range(at: 3).location != NSNotFound ? ns.substring(with: m.range(at: 3)) : "")
                let original = ((p as NSString).deletingLastPathComponent as NSString).appendingPathComponent(base)
                guard trackedDestPaths.contains(original), fm.fileExists(atPath: original) else { continue }
                // Stamped with today, not the file's date, so the keep policy gives them a year before thinning.
                guard let origRel = relative(original, to: destRoot) else { continue }
                let target = FileMover.freePath(((root(destRoot) as NSString).appendingPathComponent(stamp(now)) as NSString)
                    .appendingPathComponent(origRel))
                try fm.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try fm.moveItem(atPath: p, toPath: target)
                moved += 1
            }
        }
        try fm.createDirectory(atPath: root(destRoot), withIntermediateDirectories: true)
        fm.createFile(atPath: marker, contents: Data())
        return moved
    }
}

// MARK: Every file

extension BackupEngine {
    /// Files in the roots that the index does not keep (other kinds), walked with the scanner's rules
    /// (no hidden, system, cache, package or excluded folders; no half-finished downloads).
    public static func otherFiles(roots: [String], indexed: Set<String>, excludedPaths: Set<String>, codeProjects: Bool = false,
                                  isCancelled: (@Sendable () -> Bool)? = nil) -> [(path: String, root: String, size: Int64, modified: Date, inProject: Bool)] {
        var out: [(String, String, Int64, Date, Bool)] = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .isPackageKey, .isHiddenKey]
        guard let scratch = try? FileIndex.inMemory() else { return [] }
        let scanner = Scanner(index: scratch, excludedPaths: excludedPaths)
        var projects: [String] = []
        for root in roots {
            guard let walker = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: keys,
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                              errorHandler: { _, _ in true }) else { continue }
            for case let url as URL in walker {
                if isCancelled?() == true { return out }
                guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                let path = url.standardizedFileURL.path
                if v.isDirectory == true {
                    if DocumentPackages.isDocument(url) { walker.skipDescendants(); continue }
                    if projects.contains(where: { path.hasPrefix($0 + "/") }) {
                        // Inside a code project being backed up: no build output or dependencies.
                        if ScanUnits.buildFolders.contains(url.lastPathComponent) { walker.skipDescendants() }
                        continue
                    }
                    if path != root, let unit = ScanUnits.detect(path) {
                        if unit.0 == .code && codeProjects { projects.append(path) } else { walker.skipDescendants() }
                        continue
                    }
                    if scanner.shouldSkipFolder(path: path, name: url.lastPathComponent, isPackage: v.isPackage == true,
                                                isHidden: v.isHidden == true, root: root) { walker.skipDescendants() }
                    continue
                }
                guard v.isRegularFile == true, v.isHidden != true, !indexed.contains(path),
                      !FolderWatchPlanner.partialExtensions.contains(url.pathExtension.lowercased()),
                      !url.lastPathComponent.hasSuffix(".organizer-partial") else { continue }
                out.append((path, root, Int64(v.fileSize ?? 0), v.contentModificationDate ?? .distantPast,
                            projects.contains { path.hasPrefix($0 + "/") }))
            }
        }
        return out.map { (path: $0.0, root: $0.1, size: $0.2, modified: $0.3, inProject: $0.4) }
    }

    /// Backs up files of other kinds. Unchanged files (same size and date as last time) are skipped;
    /// a changed one keeps its previous copy as a version. Returns how many were copied.
    public func runOtherFiles(roots: [String], destRoot: String, indexed: Set<String>, excludedPaths: Set<String>,
                              codeProjects: Bool = false, onlyInsideProjects: Bool = false, isCancelled: (@Sendable () -> Bool)? = nil, failed: inout [String]) throws -> Int {
        let fm = FileManager.default
        let names = Self.destinationNames(for: roots)
        var known: [String: (size: Int64, modified: Double)] = [:]
        for r in try index.db.query("SELECT path, size, modified FROM backup_extras WHERE dest_root=?", [destRoot]) {
            if let p = r.string("path") { known[p] = (r.int("size") ?? -1, r.double("modified") ?? 0) }
        }
        var copied = 0
        for f in Self.otherFiles(roots: roots, indexed: indexed, excludedPaths: excludedPaths, codeProjects: codeProjects,
                                 isCancelled: isCancelled) {
            if isCancelled?() == true { break }
            if onlyInsideProjects, !f.inProject { continue }
            let rel = String(f.path.dropFirst(f.root.count + 1))
            let dest = (destRoot as NSString).appendingPathComponent("\(names[f.root] ?? (f.root as NSString).lastPathComponent)/\(rel)")
            if let k = known[f.path], k.size == f.size, abs(k.modified - f.modified.timeIntervalSince1970) < 1, fm.fileExists(atPath: dest) { continue }
            do {
                let sha = try Fingerprint.sha256(of: URL(fileURLWithPath: f.path))
                try fm.createDirectory(atPath: (dest as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                if !(fm.fileExists(atPath: dest) && (try? Fingerprint.sha256(of: URL(fileURLWithPath: dest))) == sha) {
                    try copyVerified(from: f.path, to: dest, expectedSha: sha, destRoot: destRoot)
                    copied += 1
                }
                try index.db.execute("""
                    INSERT OR REPLACE INTO backup_extras (path, dest_root, dest_path, size, modified, sha256, copied_at)
                    VALUES (?,?,?,?,?,?,?)
                    """, [f.path, destRoot, dest, f.size, f.modified.timeIntervalSince1970, sha, Date()])
            } catch {
                failed.append(f.path)
            }
        }
        return copied
    }
}

// MARK: Restore

/// A file or folder on the backup drive.
public struct BackupEntry: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let isFolder: Bool
    public let size: Int64
    public let modified: Date?
    public var name: String { (path as NSString).lastPathComponent }
}

public enum BackupBrowser {
    static func hidden(_ name: String) -> Bool { name.hasPrefix(".") || name.hasSuffix(".organizer-partial") }

    /// What is in a folder of the backup, folders first.
    public static func list(_ dir: String) -> [BackupEntry] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { !hidden($0) }.compactMap { n -> BackupEntry? in
            let p = (dir as NSString).appendingPathComponent(n)
            guard let a = try? fm.attributesOfItem(atPath: p) else { return nil }
            let isDir = (a[.type] as? FileAttributeType) == .typeDirectory
            return BackupEntry(path: p, isFolder: isDir, size: (a[.size] as? NSNumber)?.int64Value ?? 0, modified: a[.modificationDate] as? Date)
        }.sorted { $0.isFolder != $1.isFolder ? $0.isFolder : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Files and folders whose name contains every word of `query`.
    public static func search(_ destRoot: String, query: String, limit: Int = 300) -> [BackupEntry] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty, let e = FileManager.default.enumerator(atPath: destRoot) else { return [] }
        var out: [BackupEntry] = []
        while let rel = e.nextObject() as? String {
            let name = (rel as NSString).lastPathComponent
            if hidden(name) { e.skipDescendants(); continue }
            let lower = name.lowercased()
            guard words.allSatisfy(lower.contains) else { continue }
            let isDir = (e.fileAttributes?[.type] as? FileAttributeType) == .typeDirectory
            out.append(BackupEntry(path: (destRoot as NSString).appendingPathComponent(rel), isFolder: isDir,
                                   size: (e.fileAttributes?[.size] as? NSNumber)?.int64Value ?? 0,
                                   modified: e.fileAttributes?[.modificationDate] as? Date))
            if out.count >= limit { break }
        }
        return out
    }

    /// Where a backup copy (or an old version of it) came from on the Mac, or nil when its folder is no longer chosen.
    public static func originalPath(of backupPath: String, destRoot: String, roots: [String]) -> String? {
        var rel = BackupVersions.relative(backupPath, to: destRoot)
        if let r = rel, r.hasPrefix(BackupVersions.folderName + "/") {
            // ".Hearthbox Versions/<stamp>/<folder>/…"
            rel = r.split(separator: "/", maxSplits: 2).dropFirst(2).first.map(String.init)
        }
        guard let rel, !rel.isEmpty else { return nil }
        let folder = String(rel.split(separator: "/").first ?? "")
        let rest = String(rel.dropFirst(folder.count)).drop { $0 == "/" }
        guard let root = BackupEngine.destinationNames(for: roots).first(where: { $0.value == folder })?.key else { return nil }
        return rest.isEmpty ? root : (root as NSString).appendingPathComponent(String(rest))
    }
}

public struct RestoreItem: Hashable, Sendable {
    public let from: String
    public let to: String
}

public struct RestoreReport: Sendable {
    public var batch: String
    public var restored = 0
    public var failed: [String] = []
}

public struct BackupRestorer: Sendable {
    public let index: FileIndex
    public init(index: FileIndex) { self.index = index }

    /// What restoring `items` (files or folders on the backup) would do. To the original place, or
    /// into `folder`. Never onto an existing file: a taken name gets " (2)".
    public func plan(_ items: [String], destRoot: String, roots: [String], into folder: String? = nil) -> [RestoreItem] {
        let fm = FileManager.default
        var out: [RestoreItem] = []
        var taken = Set<String>()
        func add(_ from: String, _ to: String) {
            let free = FileMover.freePath(to, taken: taken)
            taken.insert(free)
            out.append(RestoreItem(from: from, to: free))
        }
        for item in items {
            let base: String
            if let folder { base = (folder as NSString).appendingPathComponent((item as NSString).lastPathComponent) }
            else if let o = BackupBrowser.originalPath(of: item, destRoot: destRoot, roots: roots) { base = o }
            else { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: item, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                guard let e = fm.enumerator(atPath: item) else { continue }
                while let rel = e.nextObject() as? String {
                    let name = (rel as NSString).lastPathComponent
                    if BackupBrowser.hidden(name) { e.skipDescendants(); continue }
                    if (e.fileAttributes?[.type] as? FileAttributeType) == .typeDirectory { continue }
                    add((item as NSString).appendingPathComponent(rel), (base as NSString).appendingPathComponent(rel))
                }
            } else {
                add(item, base)
            }
        }
        return out
    }

    /// Copies the files back, each checked against the backup copy, as one History entry Undo can
    /// take back (restored files go to the Trash). Never overwrites.
    public func restore(_ plan: [RestoreItem], label: String) throws -> RestoreReport {
        let fm = FileManager.default
        let batch = UUID().uuidString
        var report = RestoreReport(batch: batch)
        try index.db.execute("INSERT OR REPLACE INTO batches (batch, label, at) VALUES (?,?,?)", [batch, label, Date()])
        for item in plan {
            do {
                let to = FileMover.freePath(item.to)  // something may have appeared since the plan
                try fm.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                let tmp = ((to as NSString).deletingLastPathComponent as NSString).appendingPathComponent(".hearthbox-restoring-\(UUID().uuidString)")
                try fm.copyItem(atPath: item.from, toPath: tmp)
                guard try Fingerprint.sha256(of: URL(fileURLWithPath: tmp)) == Fingerprint.sha256(of: URL(fileURLWithPath: item.from)) else {
                    try? fm.removeItem(atPath: tmp)
                    throw CocoaError(.fileReadCorruptFile)
                }
                try index.db.execute("INSERT INTO moves (batch, from_path, to_path, at, status, op) VALUES (?,?,?,?, 'pending', 'restore')",
                                     [batch, item.from, to, Date()])
                let rowID = try index.db.query("SELECT last_insert_rowid() AS id").first?.int("id") ?? 0
                // Never onto a file: moveItem fails if `to` exists.
                do { try fm.moveItem(atPath: tmp, toPath: to) } catch {
                    try? fm.removeItem(atPath: tmp)
                    _ = try? index.db.execute("DELETE FROM moves WHERE id=?", [rowID])
                    throw error
                }
                try index.db.execute("UPDATE moves SET status='done' WHERE id=?", [rowID])
                report.restored += 1
            } catch {
                report.failed.append(item.from)
            }
        }
        if report.restored == 0 { try index.db.execute("DELETE FROM batches WHERE batch=?", [batch]) }
        return report
    }
}
