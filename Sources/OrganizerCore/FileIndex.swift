import Foundation

/// The library index: every file the app knows about, with its fingerprint and metadata.
/// Stored in SQLite so later scans only look at new or changed files.
public final class FileIndex: @unchecked Sendable {
    public let db: SQLiteDatabase

    public init(path: String) throws {
        db = try SQLiteDatabase(path: path)
        if path != ":memory:" {
            for p in [path, path + "-wal", path + "-shm"] { DataProtection.restrictFile(p) }
        }
        try migrate()
    }

    /// In-memory index, used by tests.
    public static func inMemory() throws -> FileIndex { try FileIndex(path: ":memory:") }

    private func migrate() throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS files (
            path TEXT PRIMARY KEY, root TEXT NOT NULL, size INTEGER NOT NULL, modified REAL NOT NULL,
            sha256 TEXT NOT NULL, kind TEXT NOT NULL, captured REAL, width INTEGER, height INTEGER,
            lat REAL, lon REAL, camera TEXT, phash INTEGER, seen REAL NOT NULL)
        """)
        try db.execute("CREATE INDEX IF NOT EXISTS files_sha ON files(sha256)")
        try db.execute("CREATE INDEX IF NOT EXISTS files_root ON files(root)")
        try db.execute("CREATE INDEX IF NOT EXISTS files_kind ON files(kind)")
        try db.execute("""
        CREATE TABLE IF NOT EXISTS backups (
            path TEXT NOT NULL, dest_root TEXT NOT NULL, dest_path TEXT NOT NULL, sha256 TEXT NOT NULL,
            copied_at REAL NOT NULL, verified_at REAL NOT NULL, PRIMARY KEY (path, dest_root))
        """)
        try db.execute("""
        CREATE TABLE IF NOT EXISTS moves (
            id INTEGER PRIMARY KEY AUTOINCREMENT, batch TEXT NOT NULL, from_path TEXT NOT NULL,
            to_path TEXT NOT NULL, at REAL NOT NULL, undone INTEGER NOT NULL DEFAULT 0)
        """)
        try db.execute("""
        CREATE TABLE IF NOT EXISTS topic_choices (
            keyword TEXT PRIMARY KEY, topic TEXT NOT NULL, at REAL NOT NULL)
        """)

        // Version 2: two-phase scanning. `fingerprinted` is NULL while a file waits in the
        // background queue for its SHA-256 (and perceptual hash for photos).
        let columns = Set(try db.query("PRAGMA table_info(files)").compactMap { $0.string("name") })
        if !columns.contains("fingerprinted") {
            try db.execute("ALTER TABLE files ADD COLUMN fingerprinted REAL")
            // Files indexed by version 1 were fingerprinted during the scan.
            try db.execute("UPDATE files SET fingerprinted=seen WHERE sha256 != ''")
        }
        try db.execute("CREATE INDEX IF NOT EXISTS files_pending ON files(fingerprinted) WHERE fingerprinted IS NULL")
        // What the AI read in each document. `modified` is the file's date when it was read, so a
        // changed file goes back into the queue.
        try db.execute("""
        CREATE TABLE IF NOT EXISTS doc_analysis (
            path TEXT PRIMARY KEY, modified REAL NOT NULL, topic TEXT NOT NULL, summary TEXT NOT NULL,
            confidence REAL NOT NULL, engine TEXT NOT NULL, suggested_name TEXT, analyzed_at REAL NOT NULL)
        """)
        try migrateToVersion3()
        try migrateToVersion4()
        try migrateToVersion5()
        try migrateToVersion6()
        try migrateToVersion7()
        try migrateToVersion8()
        try migrateToVersion9()
        try migrateToVersion10()
        try migrateToVersion11()
        try migrateToVersion12()
        try migrateToVersion13()
        try migrateToVersion14()
        try migrateToVersion15()
        try db.execute("PRAGMA user_version=\(Self.currentSchemaVersion)")
    }

    func addColumnIfMissing(_ table: String, _ column: String, _ type: String) throws {
        let columns = Set(try db.query("PRAGMA table_info(\(table))").compactMap { $0.string("name") })
        if !columns.contains(column) { try db.execute("ALTER TABLE \(table) ADD COLUMN \(column) \(type)") }
    }

    /// 1: files, backups, moves. 2: background queue + AI results. 3: family, faces, Finder tags.
    /// 4: favourites, shot scores and stacks, family marks, albums, places, video lengths.
    /// 5: search. 6: crash-safe move journal (pending/done) and a label per batch (History).
    /// 7: the Apple Photos library as a separate, read-only source. 8: important dates in documents; backup of other files; restore journal.
    /// 9: folders kept whole (code projects, app libraries, virtual machines).
    /// 10: drives and where library and backup folders sit on them.
    /// 11: the backup pool.
    public static let currentSchemaVersion = 15

    func migrateToVersion7() throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS apple_photos (
                local_id TEXT PRIMARY KEY, created REAL, lat REAL, lon REAL, video INTEGER NOT NULL DEFAULT 0,
                favorite INTEGER NOT NULL DEFAULT 0, width INTEGER NOT NULL DEFAULT 0, height INTEGER NOT NULL DEFAULT 0,
                size INTEGER NOT NULL DEFAULT 0, duration REAL NOT NULL DEFAULT 0, phash INTEGER,
                hash_failed INTEGER NOT NULL DEFAULT 0, seen REAL NOT NULL)
            """)
        try db.execute("CREATE INDEX IF NOT EXISTS apple_photos_created ON apple_photos(created)")
    }

    func migrateToVersion6() throws {
        // A move is journalled as pending before the file moves and marked done after the index
        // follows; launch reconciles pending rows left by a crash. Rows from older versions are done.
        try addColumnIfMissing("moves", "status", "TEXT NOT NULL DEFAULT 'done'")
        try db.execute("CREATE INDEX IF NOT EXISTS moves_batch ON moves(batch)")
        try db.execute("CREATE INDEX IF NOT EXISTS moves_to ON moves(to_path)")
        // One row per batch of changes: what the user saw ("Organized 300 photos") and when.
        try db.execute("""
            CREATE TABLE IF NOT EXISTS batches (batch TEXT PRIMARY KEY, label TEXT NOT NULL, at REAL NOT NULL)
            """)
        // Files whose content is only in iCloud: indexed from metadata, never read (see CloudFiles).
        try addColumnIfMissing("files", "cloud", "INTEGER NOT NULL DEFAULT 0")
    }

    public var schemaVersion: Int { Int((try? db.query("PRAGMA user_version").first?.int("user_version")) ?? 0) }

    // MARK: Files

    /// Inserts or replaces a file. A file with an empty `sha256` waits in the background queue
    /// for its fingerprint; one with a fingerprint counts as done.
    public func upsert(_ f: IndexedFile, seen: Date = Date()) throws {
        let fingerprinted: Date? = f.sha256.isEmpty ? nil : seen
        try db.execute("""
        INSERT INTO files (path, root, size, modified, sha256, kind, captured, width, height, lat, lon, camera, phash, seen, fingerprinted, cloud)
        VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(path) DO UPDATE SET root=excluded.root, size=excluded.size, modified=excluded.modified,
            sha256=excluded.sha256, kind=excluded.kind, captured=excluded.captured, width=excluded.width,
            height=excluded.height, lat=excluded.lat, lon=excluded.lon, camera=excluded.camera,
            phash=excluded.phash, seen=excluded.seen, fingerprinted=excluded.fingerprinted, cloud=excluded.cloud
        """, [f.path, f.root, f.size, f.modified, f.sha256, f.kind.rawValue, f.captured, f.pixelWidth, f.pixelHeight,
              f.latitude, f.longitude, f.cameraModel, f.perceptualHash, seen, fingerprinted, f.inCloud ? 1 : 0])
    }

    // MARK: Background queue

    /// Files still waiting for a fingerprint, oldest first.
    public func filesNeedingFingerprint(limit: Int, kinds: Set<FileKind>? = nil) throws -> [IndexedFile] {
        guard let kinds else {
            return try db.query("SELECT * FROM files WHERE fingerprinted IS NULL ORDER BY seen, path LIMIT ?", [limit]).map(Self.decode)
        }
        let marks = kinds.map { _ in "?" }.joined(separator: ",")
        return try db.query("SELECT * FROM files WHERE fingerprinted IS NULL AND kind IN (\(marks)) ORDER BY seen, path LIMIT ?",
                            kinds.map(\.rawValue).sorted() + [limit]).map(Self.decode)
    }

    public func pendingFingerprintCount() throws -> Int {
        Int(try db.query("SELECT COUNT(*) AS n FROM files WHERE fingerprinted IS NULL").first?.int("n") ?? 0)
    }

    /// Records a fingerprint. An empty `sha256` means the file could not be read: it leaves the
    /// queue but is never treated as a duplicate or backed up until it changes.
    public func setFingerprint(path: String, sha256: String, perceptualHash: UInt64?, at: Date = Date()) throws {
        try db.execute("UPDATE files SET sha256=?, phash=?, fingerprinted=? WHERE path=?",
                       [sha256, perceptualHash, at, path])
    }

    /// Documents the AI has not read yet, or that changed since it read them.
    public func documentsNeedingAnalysis(limit: Int) throws -> [IndexedFile] {
        try db.query("""
            SELECT f.* FROM files f LEFT JOIN doc_analysis a ON a.path = f.path
            WHERE f.kind = 'document' AND f.cloud = 0 AND \(ProcessOnce.notExtra) AND (a.path IS NULL OR a.modified != f.modified)
            ORDER BY f.seen, f.path LIMIT ?
            """, [limit]).map(Self.decode)
    }

    public func pendingAnalysisCount() throws -> Int {
        Int(try db.query("""
            SELECT COUNT(*) AS n FROM files f LEFT JOIN doc_analysis a ON a.path = f.path
            WHERE f.kind = 'document' AND f.cloud = 0 AND \(ProcessOnce.notExtra) AND (a.path IS NULL OR a.modified != f.modified)
            """).first?.int("n") ?? 0)
    }

    public func saveAnalysis(_ a: DocumentAnalysis) throws {
        try db.execute("""
            INSERT OR REPLACE INTO doc_analysis (path, modified, topic, summary, confidence, engine, suggested_name, analyzed_at,
                                                 person_id, person_source, people_version)
            VALUES (?,?,?,?,?,?,?,?,?,?,?)
            """, [a.path, a.fileModified, a.suggestion.topic, a.suggestion.summary, a.suggestion.confidence,
                  a.suggestion.engine, a.suggestion.suggestedName, a.analyzedAt,
                  a.personID, a.personSource.rawValue, a.peopleVersion])
    }

    /// Every stored analysis for files still in the index (current or not), keyed by path.
    public func analyses() throws -> [String: DocumentAnalysis] {
        var out: [String: DocumentAnalysis] = [:]
        for r in try db.query("SELECT a.* FROM doc_analysis a JOIN files f ON f.path = a.path") {
            guard let p = r.string("path") else { continue }
            out[p] = DocumentAnalysis(
                path: p, fileModified: r.date("modified") ?? .distantPast,
                suggestion: TopicSuggestion(topic: r.string("topic") ?? Topics.needsYourCall, summary: r.string("summary") ?? "",
                                            confidence: r.double("confidence") ?? 0, engine: r.string("engine") ?? "",
                                            suggestedName: r.string("suggested_name")),
                analyzedAt: r.date("analyzed_at") ?? .distantPast,
                personID: r.int("person_id"),
                personSource: PersonSource(rawValue: r.string("person_source") ?? "") ?? .none,
                peopleVersion: Int(r.int("people_version") ?? 0))
        }
        return out
    }

    /// Sends a changed document back to the AI queue (its old reading stays visible until then).
    public func markAnalysisStale(path: String) throws {
        try db.execute("UPDATE doc_analysis SET modified=-1 WHERE path=?", [path])
    }

    /// Forgets every AI result so all documents are read again.
    public func clearAnalyses() throws {
        try db.execute("DELETE FROM doc_analysis")
    }

    public func markSeen(path: String, at: Date) throws {
        try db.execute("UPDATE files SET seen=? WHERE path=?", [at, path])
    }

    public func file(at path: String) throws -> IndexedFile? {
        try db.query("SELECT * FROM files WHERE path=?", [path]).first.map(Self.decode)
    }

    public func files(kind: FileKind? = nil, root: String? = nil) throws -> [IndexedFile] {
        var sql = "SELECT * FROM files WHERE 1=1"
        var params: [Any?] = []
        if let kind { sql += " AND kind=?"; params.append(kind.rawValue) }
        if let root { sql += " AND root=?"; params.append(root) }
        return try db.query(sql + " ORDER BY COALESCE(captured, modified)", params).map(Self.decode)
    }

    public func count(kind: FileKind? = nil) throws -> Int {
        let rows = kind == nil ? try db.query("SELECT COUNT(*) AS n FROM files")
                               : try db.query("SELECT COUNT(*) AS n FROM files WHERE kind=?", [kind!.rawValue])
        return Int(rows.first?.int("n") ?? 0)
    }

    /// Removes rows under `root` that were not seen since `before` (the file is gone). Returns how many.
    @discardableResult
    public func removeUnseen(root: String, before: Date) throws -> Int {
        let n = try db.execute("DELETE FROM files WHERE root=? AND seen<?", [root, before])
        if n > 0 { try deleteOrphanRows() }
        return n
    }

    /// Removes rows under `folder` (in `root`) not seen since `before`: files that left a folder a
    /// watcher reported. Returns how many.
    @discardableResult
    public func removeUnseen(root: String, under folder: String, before: Date) throws -> Int {
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        let n = try db.execute("DELETE FROM files WHERE root=? AND substr(path, 1, ?)=? AND seen<?",
                               [root, prefix.unicodeScalars.count, prefix, before])
        if n > 0 { try deleteOrphanRows() }
        return n
    }

    /// Removes a file, or a folder's files, that no longer exist. Returns how many rows went.
    @discardableResult
    public func removeTree(_ path: String) throws -> Int {
        let prefix = path + "/"
        let n = try db.execute("DELETE FROM files WHERE path=? OR substr(path, 1, ?)=?", [path, prefix.unicodeScalars.count, prefix])
        if n > 0 { try deleteOrphanRows() }
        return n
    }

    public func remove(path: String) throws {
        try db.execute("DELETE FROM files WHERE path=?", [path])
        try deletePathRows(path)
    }

    /// Updates the path of a file after it was moved, keeping its fingerprint and metadata.
    public func move(from: String, to: String, newRoot: String? = nil) throws {
        if let newRoot {
            try db.execute("UPDATE files SET path=?, root=? WHERE path=?", [to, newRoot, from])
        } else {
            try db.execute("UPDATE files SET path=? WHERE path=?", [to, from])
        }
        // The AI's reading still applies after a move or rename (and again after an undo). A name
        // suggestion is only offered while the current name is meaningless, so it can stay.
        // Favourites, scores, stacks and albums follow the file too.
        try movePathRows(from: from, to: to)
    }

    static func decode(_ r: SQLRow) -> IndexedFile {
        IndexedFile(
            path: r.string("path") ?? "", root: r.string("root") ?? "", size: r.int("size") ?? 0,
            modified: r.date("modified") ?? .distantPast, sha256: r.string("sha256") ?? "",
            kind: FileKind(rawValue: r.string("kind") ?? "") ?? .other, captured: r.date("captured"),
            pixelWidth: r.int("width").map(Int.init), pixelHeight: r.int("height").map(Int.init),
            latitude: r.double("lat"), longitude: r.double("lon"), cameraModel: r.string("camera"),
            perceptualHash: r.int("phash").map { UInt64(bitPattern: $0) }, inCloud: (r.int("cloud") ?? 0) != 0)
    }

    // MARK: Learned topic choices (documents)

    public func rememberTopic(_ topic: String, forKeyword keyword: String) throws {
        try db.execute("INSERT OR REPLACE INTO topic_choices (keyword, topic, at) VALUES (?,?,?)",
                       [keyword.lowercased(), topic, Date()])
    }

    public func learnedTopics() throws -> [String: String] {
        var out: [String: String] = [:]
        for r in try db.query("SELECT keyword, topic FROM topic_choices") {
            if let k = r.string("keyword"), let t = r.string("topic") { out[k] = t }
        }
        return out
    }
}
