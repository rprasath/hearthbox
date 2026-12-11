import Foundation

/// Step 7 (plan v2): thumbnails, faces, photo content, quality, document text and AI reading are
/// done once per content, on one copy: the library's when there is one, else the copy the keeper
/// rule picks. The other copies are listed in `extra_copies`, which the background queues skip.
/// An empty list (before 1.5) means every file is processed, as before.
public enum ProcessOnce {
    /// The condition the background queries add (files aliased `f`).
    public static let notExtra = "f.path NOT IN (SELECT path FROM extra_copies)"

    /// Paths to skip: every copy of a content but one.
    public static func extras(_ files: [IndexedFile], libraryRoots: [String]) -> Set<String> {
        var bySha: [String: [IndexedFile]] = [:]
        for f in files where !f.sha256.isEmpty && !f.inCloud { bySha[f.sha256, default: []].append(f) }
        var out = Set<String>()
        for (_, group) in bySha where group.count > 1 {
            guard let keep = FolderPairs.keeper(group, libraryRoots: libraryRoots, isPreferredDrive: { !$0.hasPrefix("/Volumes/") }) else { continue }
            for f in group where f.path != keep.path { out.insert(f.path) }
        }
        return out
    }

    /// Rewrites the list from the index. Returns how many copies are skipped.
    @discardableResult
    public static func refresh(_ index: FileIndex, libraryRoots: [String]) throws -> Int {
        let skip = extras(try index.files(), libraryRoots: libraryRoots)
        try index.db.transaction {
            try index.db.execute("DELETE FROM extra_copies")
            for p in skip { try index.db.execute("INSERT OR IGNORE INTO extra_copies (path) VALUES (?)", [p]) }
        }
        return skip.count
    }

    public static func skipped(_ index: FileIndex) throws -> Set<String> {
        Set(try index.db.query("SELECT path FROM extra_copies").compactMap { $0.string("path") })
    }
}

extension FileIndex {
    /// Version 15: the copies step 7 skips.
    func migrateToVersion15() throws {
        try db.execute("CREATE TABLE IF NOT EXISTS extra_copies (path TEXT PRIMARY KEY)")
    }
}

/// The regular routine after setup: one line on Home about the last 7 days.
public struct WeeklySummary: Equatable, Sendable {
    public var newFiles = 0
    public var organized = 0
    public var backedUp = 0
    public var toReview = 0

    public init() {}

    public static func make(_ index: FileIndex, now: Date = Date()) throws -> WeeklySummary {
        let since = now.addingTimeInterval(-7 * 86_400)
        func n(_ sql: String) throws -> Int { Int(try index.db.query(sql, [since]).first?.int("n") ?? 0) }
        var w = WeeklySummary()
        w.newFiles = try n("SELECT COUNT(*) AS n FROM files WHERE fingerprinted >= ?")
        w.organized = try n("SELECT COUNT(*) AS n FROM moves WHERE at >= ? AND COALESCE(undone, 0) = 0 AND to_path NOT LIKE '%/Review/%' AND to_path NOT LIKE '%/Hearthbox Review/%'")
        w.toReview = try n("SELECT COUNT(*) AS n FROM moves WHERE at >= ? AND COALESCE(undone, 0) = 0 AND (to_path LIKE '%/Review/%' OR to_path LIKE '%/Hearthbox Review/%')")
        w.backedUp = try n("SELECT COUNT(*) AS n FROM backups WHERE copied_at >= ?")
        return w
    }

    public var line: String {
        var parts: [String] = []
        parts.append(newFiles == 0 ? "no new files" : "\(newFiles.formatted()) new file\(newFiles == 1 ? "" : "s")")
        if organized > 0 { parts.append("\(organized.formatted()) organized") }
        if toReview > 0 { parts.append("\(toReview.formatted()) extra cop\(toReview == 1 ? "y" : "ies") to Review") }
        if backedUp > 0 { parts.append("\(backedUp.formatted()) backed up") }
        return "This week: " + parts.joined(separator: " · ")
    }
}
