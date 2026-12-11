import Foundation

/// A planned move of one file.
public struct PlannedMove: Hashable, Sendable, Identifiable {
    public var id: String { from }
    public let from: String
    /// Same as `from` for a change that only adds Finder tags.
    public let to: String
    /// Finder tags added to the file (after the move). Undo restores the tags it had before.
    public var addTags: [String]
    public init(from: String, to: String, addTags: [String] = []) { self.from = from; self.to = to; self.addTags = addTags }

    public var isMove: Bool { from != to }
    public var isRename: Bool { (from as NSString).lastPathComponent != (to as NSString).lastPathComponent }
}

/// Reads and writes macOS Finder tags (the coloured labels in Finder).
public enum FinderTags {
    public static func get(_ path: String) -> [String] {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
    }

    public static func set(_ tags: [String], on path: String) throws {
        // NSURL is used because URLResourceValues.tagNames is read-only in Swift.
        try (URL(fileURLWithPath: path) as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
    }
}

public struct MoveReport: Sendable {
    public var batch: String
    public var moved = 0
    public var tagged = 0
    public var skipped: [String] = []
}

/// Review: the folder where Hearthbox parks files instead of deleting them (extra duplicate copies,
/// clutter, photos you removed). Each reason has its own subfolder. From the Review screen you
/// restore them or move them to the Trash.
public enum ReviewFolder {
    /// A name no one else uses, so a folder of the user's own called "Review" is never hidden.
    public static let name = "Hearthbox Review"
    /// Versions before 0.2 parked duplicates here. Still read as a Review folder; never renamed.
    public static let legacyName = "Review (duplicates)"
    public static let names: Set<String> = [name, legacyName]
}

/// Moves files, never overwriting anything, and records every move in a journal so a
/// whole batch can be undone.
public struct FileMover: Sendable {
    public let index: FileIndex
    public init(index: FileIndex) { self.index = index }

    /// Returns `path`, or "name (2).ext", "name (3).ext"… if something already exists there.
    public static func freePath(_ path: String, taken: Set<String> = []) -> String {
        let fm = FileManager.default
        if !fm.fileExists(atPath: path) && !taken.contains(path) { return path }
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        let dir = url.deletingLastPathComponent().path
        var n = 2
        while true {
            let name = ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)"
            let candidate = (dir as NSString).appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate) && !taken.contains(candidate) { return candidate }
            n += 1
        }
    }

    /// Test hook: called after a file was moved and before the index follows it. A throw here
    /// stands in for a crash or a database error at the worst moment.
    var afterFileMoved: (@Sendable (String) throws -> Void)?

    /// Applies the moves as one batch. `label` is what the History screen shows ("Organized 300 photos").
    /// Each move is journalled as pending before the file moves and marked done once the index
    /// follows, so a crash in between is put right at the next launch (`reconcile`).
    public func apply(_ moves: [PlannedMove], newRoot: String? = nil, label: String = "") throws -> MoveReport {
        try apply(moves, newRoots: newRoot.map { [$0] } ?? [], label: label)
    }

    /// `newRoots`: the library's bases; a file moved into one joins it (the deepest that holds it).
    public func apply(_ moves: [PlannedMove], newRoots: [String], label: String = "") throws -> MoveReport {
        let batch = UUID().uuidString
        var report = MoveReport(batch: batch)
        let fm = FileManager.default
        let label = label.isEmpty ? "Changed \(moves.count) files" : label
        try index.db.execute("INSERT OR REPLACE INTO batches (batch, label, at) VALUES (?,?,?)", [batch, label, Date()])
        for m in moves where m.from != m.to || !m.addTags.isEmpty {
            guard fm.fileExists(atPath: m.from) else { report.skipped.append(m.from); continue }
            var dest = m.from
            do {
                if m.from != m.to {
                    dest = Self.freePath(m.to)
                    try fm.createDirectory(atPath: (dest as NSString).deletingLastPathComponent,
                                           withIntermediateDirectories: true)
                    try index.db.execute("INSERT INTO moves (batch, from_path, to_path, at, status) VALUES (?,?,?,?, 'pending')",
                                         [batch, m.from, dest, Date()])
                    let rowID = try index.db.query("SELECT last_insert_rowid() AS id").first?.int("id") ?? 0
                    do {
                        try fm.moveItem(atPath: m.from, toPath: dest)
                    } catch {
                        // Nothing moved: the journal row goes too.
                        _ = try? index.db.execute("DELETE FROM moves WHERE id=?", [rowID])
                        throw error
                    }
                    try afterFileMoved?(dest)
                    try finish(rowID: rowID, from: m.from, to: dest, newRoots: newRoots)
                    report.moved += 1
                }
                if !m.addTags.isEmpty {
                    let before = FinderTags.get(dest)
                    var after = before
                    for t in m.addTags where !after.contains(t) { after.append(t) }
                    if after != before {
                        try FinderTags.set(after, on: dest)
                        try index.db.execute("INSERT INTO tag_changes (batch, path, before, after, at) VALUES (?,?,?,?,?)",
                                             [batch, dest, Self.encode(before), Self.encode(after), Date()])
                        report.tagged += 1
                    }
                }
            } catch {
                report.skipped.append(m.from)
            }
        }
        // A batch that changed nothing is not worth a line in History.
        if report.moved == 0 && report.tagged == 0 {
            let left = try index.db.query("SELECT COUNT(*) AS n FROM moves WHERE batch=?", [batch]).first?.int("n") ?? 0
            if left == 0 { try index.db.execute("DELETE FROM batches WHERE batch=?", [batch]) }
        }
        return report
    }

    /// The file is at `to`: the index follows it and the journal row is marked done.
    private func finish(rowID: Int64, from: String, to: String, newRoot: String?) throws {
        try finish(rowID: rowID, from: from, to: to, newRoots: newRoot.map { [$0] } ?? [])
    }

    private func finish(rowID: Int64, from: String, to: String, newRoots: [String]) throws {
        // A file renamed where it is keeps its root; one moved into a library base joins it.
        let root = newRoots.filter { to.hasPrefix($0 + "/") }.max { $0.count < $1.count }
        try index.db.transaction {
            try index.move(from: from, to: to, newRoot: root)
            try index.db.execute("UPDATE moves SET status='done' WHERE id=?", [rowID])
        }
    }

    /// Puts right moves a crash (or a failed index update) left half done. Run at launch.
    /// A file already at its new place is finished (the index follows it, Undo can bring it back);
    /// one still at its old place never moved, so its journal row is dropped. Returns rows settled.
    @discardableResult
    public func reconcile() throws -> Int {
        let fm = FileManager.default
        var settled = 0
        for r in try index.db.query("SELECT id, from_path, to_path, op FROM moves WHERE status='pending' ORDER BY id") {
            guard let id = r.int("id"), let from = r.string("from_path"), let to = r.string("to_path") else { continue }
            if r.string("op") == "restore" || r.string("op") == "copy" {
                // A restore copies (the backup stays): done if the copy reached its place.
                if fm.fileExists(atPath: to) { try index.db.execute("UPDATE moves SET status='done' WHERE id=?", [id]) }
                else { try index.db.execute("DELETE FROM moves WHERE id=?", [id]) }
                settled += 1
                continue
            }
            if fm.fileExists(atPath: to) && !fm.fileExists(atPath: from) {
                try finish(rowID: id, from: from, to: to, newRoot: Self.rootGuess(for: to, index: index))
            } else {
                try index.db.execute("DELETE FROM moves WHERE id=?", [id])
            }
            settled += 1
        }
        return settled
    }

    static func encode(_ tags: [String]) -> String { String(decoding: (try? JSONEncoder().encode(tags)) ?? Data("[]".utf8), as: UTF8.self) }
    static func decode(_ s: String?) -> [String] { s.flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? [] }

    /// Puts every file of a batch back where it was. Returns how many were restored.
    @discardableResult
    public func undo(batch: String) throws -> Int {
        // Tags first, while files are still where the batch put them.
        let tagRows = try index.db.query("SELECT id, path, before FROM tag_changes WHERE batch=? AND undone=0 ORDER BY id DESC", [batch])
        var untagged = 0
        for r in tagRows {
            guard let path = r.string("path"), let id = r.int("id"), FileManager.default.fileExists(atPath: path) else { continue }
            try FinderTags.set(Self.decode(r.string("before")), on: path)
            try index.db.execute("UPDATE tag_changes SET undone=1 WHERE id=?", [id])
            untagged += 1
        }
        let rows = try index.db.query(
            "SELECT id, from_path, to_path, op FROM moves WHERE batch=? AND undone=0 AND status='done' ORDER BY id DESC", [batch])
        let fm = FileManager.default
        var restored = 0
        for r in rows {
            guard let from = r.string("from_path"), let to = r.string("to_path"), let id = r.int("id") else { continue }
            if r.string("op") == "restore" || r.string("op") == "copy" {
                // Undoing a restore: the restored copy goes to the Trash (the backup still has it).
                if fm.fileExists(atPath: to) {
                    try fm.trashItem(at: URL(fileURLWithPath: to), resultingItemURL: nil)
                    _ = try? index.removeTree(to)
                }
                try index.db.execute("UPDATE moves SET undone=1 WHERE id=?", [id])
                restored += 1
                continue
            }
            guard fm.fileExists(atPath: to), !fm.fileExists(atPath: from) else { continue }
            try fm.createDirectory(atPath: (from as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try fm.moveItem(atPath: to, toPath: from)
            try index.move(from: to, to: from, newRoot: Self.rootGuess(for: from, index: index))
            try index.db.execute("UPDATE moves SET undone=1 WHERE id=?", [id])
            restored += 1
        }
        return max(restored, untagged)
    }

    /// One batch of changes, for the History screen.
    public struct Batch: Identifiable, Hashable, Sendable {
        public var id: String { batch }
        public let batch: String
        public let label: String
        public let at: Date
        /// Moves and tag changes in the batch.
        public let count: Int
        /// Of those, how many Undo can still put back.
        public let undoable: Int
        public var isUndone: Bool { undoable == 0 }
    }

    /// Every batch, newest first, with its label. Batches from before labels were kept are named by date.
    public func history(limit: Int = 500) throws -> [Batch] {
        let rows = try index.db.query("""
            SELECT batch, COUNT(*) AS n, SUM(CASE WHEN undone=0 THEN 1 ELSE 0 END) AS open, MAX(at) AS at FROM (
                SELECT batch, at, undone FROM moves WHERE status='done'
                UNION ALL SELECT batch, at, undone FROM tag_changes)
            GROUP BY batch ORDER BY at DESC LIMIT ?
            """, [limit])
        var labels: [String: String] = [:]
        for r in try index.db.query("SELECT batch, label FROM batches") {
            if let b = r.string("batch"), let l = r.string("label") { labels[b] = l }
        }
        return rows.compactMap { r in
            guard let b = r.string("batch") else { return nil }
            let at = r.date("at") ?? Date()
            let n = Int(r.int("n") ?? 0)
            let label = labels[b] ?? "Changed \(n.formatted()) files on \(at.formatted(date: .abbreviated, time: .shortened))"
            return Batch(batch: b, label: label, at: at, count: n, undoable: Int(r.int("open") ?? 0))
        }
    }

    /// The batches that can be undone, newest first.
    public func recentBatches(limit: Int = 20) throws -> [Batch] {
        Array(try history(limit: max(limit * 4, 100)).filter { !$0.isUndone }.prefix(limit))
    }

    /// Where a file now in `path` was before the newest move that put it there (for Restore).
    public func originalPath(of path: String) throws -> String? {
        try index.db.query("""
            SELECT from_path FROM moves WHERE to_path=? AND undone=0 AND status='done' AND op='move' ORDER BY id DESC LIMIT 1
            """, [path]).first?.string("from_path")
    }

    /// When the newest move put a file at `path`.
    public func movedAt(_ path: String) throws -> Date? {
        try index.db.query("SELECT at FROM moves WHERE to_path=? AND status='done' ORDER BY id DESC LIMIT 1", [path]).first?.date("at")
    }

    private static func rootGuess(for path: String, index: FileIndex) -> String? {
        let roots = (try? index.db.query("SELECT DISTINCT root FROM files"))?.compactMap { $0.string("root") } ?? []
        return roots.filter { path.hasPrefix($0 + "/") }.max(by: { $0.count < $1.count })
    }
}
