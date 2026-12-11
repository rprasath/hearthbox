import Foundation

extension FileIndex {
    /// Version 3: family profiles, who each document is about, Finder-tag journal, faces.
    func migrateToVersion3() throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS people (
            id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, profile TEXT NOT NULL, created REAL NOT NULL)
        """)
        try db.execute("CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
        try addColumnIfMissing("doc_analysis", "person_id", "INTEGER")
        try addColumnIfMissing("doc_analysis", "person_source", "TEXT")
        try addColumnIfMissing("doc_analysis", "people_version", "INTEGER NOT NULL DEFAULT 0")
        // Finder tags written by an approved batch, so Undo can put the old tags back.
        try db.execute("""
        CREATE TABLE IF NOT EXISTS tag_changes (
            id INTEGER PRIMARY KEY AUTOINCREMENT, batch TEXT NOT NULL, path TEXT NOT NULL,
            before TEXT NOT NULL, after TEXT NOT NULL, at REAL NOT NULL, undone INTEGER NOT NULL DEFAULT 0)
        """)
        // Faces found in photos. entity_id is the analyzer's current group; names and
        // corrections are kept per face so they survive re-clustering.
        try db.execute("""
        CREATE TABLE IF NOT EXISTS faces (
            face_id TEXT PRIMARY KEY, path TEXT NOT NULL, entity_id TEXT,
            x REAL NOT NULL, y REAL NOT NULL, w REAL NOT NULL, h REAL NOT NULL)
        """)
        try db.execute("CREATE INDEX IF NOT EXISTS faces_path ON faces(path)")
        try db.execute("CREATE INDEX IF NOT EXISTS faces_entity ON faces(entity_id)")
        try db.execute("CREATE TABLE IF NOT EXISTS face_people (face_id TEXT PRIMARY KEY, person_id INTEGER NOT NULL)")
        try db.execute("CREATE TABLE IF NOT EXISTS face_exclusions (face_id TEXT PRIMARY KEY)")
        // Photos already sent to the face analyzer (with the modified date at that time).
        try db.execute("CREATE TABLE IF NOT EXISTS face_scans (path TEXT PRIMARY KEY, modified REAL NOT NULL, at REAL NOT NULL)")
    }

    // MARK: Meta

    /// 1.0.1: ID numbers become labelled rows ("PAN", "Passport"…) with the same last 4.
    func migrateToVersion14() throws {
        guard (try db.query("PRAGMA user_version").first?.int("user_version") ?? 0) < 14 else { return }
        for r in try db.query("SELECT id, profile FROM people") {
            guard let id = r.int("id"), let json = r.string("profile"),
                  var p = try? JSONDecoder().decode(FamilyProfile.self, from: Data(json.utf8)) else { continue }
            p.id = id
            try db.execute("UPDATE people SET profile=? WHERE id=?", [String(decoding: try JSONEncoder().encode(p), as: UTF8.self), id])
        }
    }

    func meta(_ key: String) -> String? {
        (try? db.query("SELECT value FROM meta WHERE key=?", [key]).first?.string("value")) ?? nil
    }

    func setMeta(_ key: String, _ value: String) throws {
        try db.execute("INSERT OR REPLACE INTO meta (key, value) VALUES (?,?)", [key, value])
    }

    /// Goes up whenever family profiles change, so documents are matched to people again.
    public var peopleVersion: Int { Int(meta("people_version") ?? "0") ?? 0 }

    func bumpPeopleVersion() throws { try setMeta("people_version", String(peopleVersion + 1)) }

    // MARK: Family profiles

    public func profiles() throws -> [FamilyProfile] {
        try db.query("SELECT id, profile FROM people ORDER BY id").compactMap { r in
            guard let id = r.int("id"), let json = r.string("profile"),
                  var p = try? JSONDecoder().decode(FamilyProfile.self, from: Data(json.utf8)) else { return nil }
            p.id = id
            return p
        }
    }

    public func profile(id: Int64) throws -> FamilyProfile? { try profiles().first { $0.id == id } }

    /// Adds (id 0) or updates a profile and returns it with its id. ID numbers are cut to their last 4.
    @discardableResult
    public func saveProfile(_ profile: FamilyProfile) throws -> FamilyProfile {
        var p = profile
        // Rows without a number (an untouched default row) are not saved; only the last 4 are kept.
        p.ids = p.ids.map { var i = $0; i.last4 = FamilyProfile.lastFour(i.last4); i.label = i.label.trimmingCharacters(in: .whitespaces); return i }
            .filter { !$0.last4.isEmpty }
            .map { var i = $0; if i.label.isEmpty { i.label = "ID" }; return i }
        p.name = p.name.trimmingCharacters(in: .whitespaces)
        p.aliases = p.aliases.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let json = String(decoding: try JSONEncoder().encode(p), as: UTF8.self)
        if p.id == 0 {
            try db.execute("INSERT INTO people (name, profile, created) VALUES (?,?,?)", [p.name, json, Date()])
            p.id = try db.query("SELECT last_insert_rowid() AS id").first?.int("id") ?? 0
            try db.execute("UPDATE people SET profile=? WHERE id=?",
                           [String(decoding: try JSONEncoder().encode(p), as: UTF8.self), p.id])
        } else {
            try db.execute("UPDATE people SET name=?, profile=? WHERE id=?", [p.name, json, p.id])
        }
        try bumpPeopleVersion()
        return p
    }

    public func deleteProfile(id: Int64) throws {
        try db.transaction {
            try db.execute("DELETE FROM people WHERE id=?", [id])
            try db.execute("DELETE FROM face_people WHERE person_id=?", [id])
            try db.execute("UPDATE doc_analysis SET person_id=NULL WHERE person_id=?", [id])
            try bumpPeopleVersion()
        }
    }

    // MARK: Who a document is about

    /// Documents whose person match is older than the current profiles (and not set by the user).
    public func documentsNeedingPersonMatch(limit: Int) throws -> [IndexedFile] {
        try db.query("""
            SELECT f.* FROM files f JOIN doc_analysis a ON a.path = f.path
            WHERE a.people_version < ? AND a.modified = f.modified AND COALESCE(a.person_source,'') != 'user'
            ORDER BY f.path LIMIT ?
            """, [peopleVersion, limit]).map(Self.decode)
    }

    public func pendingPersonMatchCount() throws -> Int {
        Int(try db.query("""
            SELECT COUNT(*) AS n FROM files f JOIN doc_analysis a ON a.path = f.path
            WHERE a.people_version < ? AND a.modified = f.modified AND COALESCE(a.person_source,'') != 'user'
            """, [peopleVersion]).first?.int("n") ?? 0)
    }

    public func setPerson(_ personID: Int64?, source: String, forDocument path: String, version: Int? = nil) throws {
        try db.execute("UPDATE doc_analysis SET person_id=?, person_source=?, people_version=? WHERE path=?",
                       [personID, source, version ?? peopleVersion, path])
    }
}
