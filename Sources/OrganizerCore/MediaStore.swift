import Foundation

extension FileIndex {
    /// Version 4: favourites, video durations, shot scores and similar-shot stacks, family marks
    /// on faces, albums and place names.
    func migrateToVersion4() throws {
        try db.execute("CREATE TABLE IF NOT EXISTS favourites (path TEXT PRIMARY KEY, at REAL NOT NULL)")
        try db.execute("CREATE TABLE IF NOT EXISTS media_info (path TEXT PRIMARY KEY, modified REAL NOT NULL, duration REAL)")
        // Per-photo quality, from the background queue. feature is only kept for photos taken
        // within a couple of minutes of another (stack candidates).
        try db.execute("""
        CREATE TABLE IF NOT EXISTS shot_scores (
            path TEXT PRIMARY KEY, modified REAL NOT NULL, aesthetics REAL, utility INTEGER NOT NULL DEFAULT 0,
            sharpness REAL NOT NULL DEFAULT 0, face_quality REAL, faces INTEGER NOT NULL DEFAULT 0,
            eyes_closed TEXT NOT NULL DEFAULT '', feature TEXT, analyzed REAL NOT NULL)
        """)
        try db.execute("CREATE TABLE IF NOT EXISTS stacks (path TEXT PRIMARY KEY, stack_id TEXT NOT NULL, best INTEGER NOT NULL)")
        try db.execute("CREATE INDEX IF NOT EXISTS stacks_id ON stacks(stack_id)")
        // The user's own ticks in a stack (overrides the suggestion).
        try db.execute("CREATE TABLE IF NOT EXISTS stack_keep (path TEXT PRIMARY KEY, keep INTEGER NOT NULL)")
        try db.execute("CREATE TABLE IF NOT EXISTS face_family (face_id TEXT PRIMARY KEY)")
        try db.execute("CREATE TABLE IF NOT EXISTS person_flags (person_id INTEGER PRIMARY KEY, family INTEGER NOT NULL)")
        try db.execute("CREATE TABLE IF NOT EXISTS albums (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, created REAL NOT NULL)")
        try db.execute("""
        CREATE TABLE IF NOT EXISTS album_items (album_id INTEGER NOT NULL, path TEXT NOT NULL, added REAL NOT NULL,
            PRIMARY KEY (album_id, path))
        """)
        try db.execute("CREATE TABLE IF NOT EXISTS places (key TEXT PRIMARY KEY, name TEXT, country TEXT, at REAL NOT NULL)")
    }

    /// Tables keyed by a file's path, kept in step when a file moves or leaves the index.
    static let pathTables = ["doc_analysis", "favourites", "media_info", "shot_scores", "stacks", "stack_keep",
                             "photo_content", "doc_text", "search_items", "important_dates", "important_dates_scanned"]

    func movePathRows(from: String, to: String) throws {
        // The search row holds the old name: drop it so the file is indexed again under its new path.
        try db.execute("DELETE FROM search_items WHERE path=?", [from])
        for t in Self.pathTables { try db.execute("UPDATE OR REPLACE \(t) SET path=? WHERE path=?", [to, from]) }
        try db.execute("UPDATE OR REPLACE album_items SET path=? WHERE path=?", [to, from])
    }

    func deletePathRows(_ path: String) throws {
        for t in Self.pathTables { try db.execute("DELETE FROM \(t) WHERE path=?", [path]) }
        try db.execute("DELETE FROM album_items WHERE path=?", [path])
    }

    func deleteOrphanRows() throws {
        for t in Self.pathTables { try db.execute("DELETE FROM \(t) WHERE path NOT IN (SELECT path FROM files)") }
        try db.execute("DELETE FROM album_items WHERE path NOT IN (SELECT path FROM files)")
    }

    // MARK: Favourites

    public func favourites() throws -> Set<String> {
        Set(try db.query("SELECT path FROM favourites").compactMap { $0.string("path") })
    }

    public func setFavourite(_ on: Bool, paths: [String]) throws {
        try db.transaction {
            for p in paths {
                if on { try db.execute("INSERT OR REPLACE INTO favourites (path, at) VALUES (?,?)", [p, Date()]) }
                else { try db.execute("DELETE FROM favourites WHERE path=?", [p]) }
            }
        }
    }

    // MARK: Video durations

    public func durations() throws -> [String: Double] {
        var out: [String: Double] = [:]
        for r in try db.query("SELECT path, duration FROM media_info WHERE duration IS NOT NULL") {
            if let p = r.string("path"), let d = r.double("duration") { out[p] = d }
        }
        return out
    }

    public func setDuration(_ d: Double?, for f: IndexedFile) throws {
        try db.execute("INSERT OR REPLACE INTO media_info (path, modified, duration) VALUES (?,?,?)", [f.path, f.modified, d])
    }

    /// Videos whose length is not known yet.
    public func videosNeedingDuration(limit: Int) throws -> [IndexedFile] {
        try db.query("""
            SELECT f.* FROM files f LEFT JOIN media_info m ON m.path = f.path
            WHERE f.kind='video' AND f.cloud=0 AND \(ProcessOnce.notExtra) AND (m.path IS NULL OR m.modified != f.modified) LIMIT ?
            """, [limit]).map(Self.decode)
    }

    // MARK: Albums (made by the user; no files move)

    public struct Album: Identifiable, Hashable, Sendable {
        public let id: Int64
        public let name: String
        public let paths: [String]
    }

    @discardableResult
    public func createAlbum(_ name: String) throws -> Int64 {
        try db.execute("INSERT INTO albums (name, created) VALUES (?,?)", [name, Date()])
        return try db.query("SELECT last_insert_rowid() AS id").first?.int("id") ?? 0
    }

    public func addToAlbum(_ id: Int64, paths: [String]) throws {
        try db.transaction {
            for p in paths { try db.execute("INSERT OR IGNORE INTO album_items (album_id, path, added) VALUES (?,?,?)", [id, p, Date()]) }
        }
    }

    public func removeFromAlbum(_ id: Int64, paths: [String]) throws {
        for p in paths { try db.execute("DELETE FROM album_items WHERE album_id=? AND path=?", [id, p]) }
    }

    public func deleteAlbum(_ id: Int64) throws {
        try db.execute("DELETE FROM album_items WHERE album_id=?", [id])
        try db.execute("DELETE FROM albums WHERE id=?", [id])
    }

    public func albums() throws -> [Album] {
        let items = try db.query("SELECT album_id, path FROM album_items ORDER BY added")
        let byAlbum = Dictionary(grouping: items, by: { $0.int("album_id") ?? 0 }).mapValues { $0.compactMap { $0.string("path") } }
        return try db.query("SELECT id, name FROM albums ORDER BY created").map { r in
            let id = r.int("id") ?? 0
            return Album(id: id, name: r.string("name") ?? "", paths: byAlbum[id] ?? [])
        }
    }
}

extension FaceStore {
    // MARK: Family marks

    /// Marks a group as family (or not). Named people keep the mark on the person; unnamed
    /// groups keep it on each face, so it survives re-grouping like names do.
    public func setFamily(_ on: Bool, group: FaceGroup) throws {
        try index.db.transaction {
            if let p = group.personID {
                try index.db.execute("INSERT OR REPLACE INTO person_flags (person_id, family) VALUES (?,?)", [p, on ? 1 : 0])
            }
            for f in group.faces {
                if on { try index.db.execute("INSERT OR REPLACE INTO face_family (face_id) VALUES (?)", [f.faceID]) }
                else { try index.db.execute("DELETE FROM face_family WHERE face_id=?", [f.faceID]) }
            }
        }
    }

    public func familyMarks() throws -> FamilyMarks {
        var people: [Int64: Bool] = [:]
        for r in try index.db.query("SELECT person_id, family FROM person_flags") {
            if let p = r.int("person_id") { people[p] = (r.int("family") ?? 1) != 0 }
        }
        let faces = Set(try index.db.query("SELECT face_id FROM face_family").compactMap { $0.string("face_id") })
        return FamilyMarks(people: people, faces: faces)
    }
}

/// Who counts as family. A named person is family unless marked otherwise (everyone on the Family
/// screen is family by default); an unnamed group is family when most of its faces were marked.
public struct FamilyMarks: Sendable {
    public var people: [Int64: Bool]
    public var faces: Set<String>

    public init(people: [Int64: Bool] = [:], faces: Set<String> = []) {
        self.people = people
        self.faces = faces
    }

    public func isFamily(_ g: FaceGroup) -> Bool {
        if let p = g.personID { return people[p] ?? true }
        guard !g.faces.isEmpty else { return false }
        let marked = g.faces.filter { faces.contains($0.faceID) }.count
        return marked * 2 > g.faces.count
    }
}
