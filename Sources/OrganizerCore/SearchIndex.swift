import Foundation

// MARK: Schema version 5

extension FileIndex {
    /// Version 5: search. What is in photos (labels, words), the full text and names in documents,
    /// and an FTS5 index over everything, kept up to date by the background queue.
    func migrateToVersion5() throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS photo_content (
                path TEXT PRIMARY KEY, modified REAL NOT NULL, labels TEXT NOT NULL DEFAULT '',
                text TEXT NOT NULL DEFAULT '', analyzed REAL NOT NULL)
            """)
        try db.execute("""
            CREATE TABLE IF NOT EXISTS doc_text (
                path TEXT PRIMARY KEY, modified REAL NOT NULL, text TEXT NOT NULL DEFAULT '',
                entities TEXT NOT NULL DEFAULT '[]', ocr_pages INTEGER NOT NULL DEFAULT 0, analyzed REAL NOT NULL)
            """)
        // One row per searchable file. `source` says what the row was built from; when any of it
        // changes the row is built again. `id` is the FTS row id.
        try db.execute("""
            CREATE TABLE IF NOT EXISTS search_items (
                id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, kind TEXT NOT NULL, date REAL,
                source TEXT NOT NULL, dirty INTEGER NOT NULL DEFAULT 0)
            """)
        try db.execute("CREATE INDEX IF NOT EXISTS search_items_dirty ON search_items(dirty) WHERE dirty=1")
        try db.execute("""
            CREATE VIRTUAL TABLE IF NOT EXISTS search_fts USING fts5(
                title, body, labels, people, places, dates, entities, topic,
                tokenize = 'unicode61 remove_diacritics 2', prefix = '2 3')
            """)
        try db.execute("""
            CREATE TRIGGER IF NOT EXISTS search_items_gone AFTER DELETE ON search_items
            BEGIN DELETE FROM search_fts WHERE rowid = old.id; END
            """)
        // What this Mac's Spotlight holds, so files that leave the index leave Spotlight too.
        try db.execute("CREATE TABLE IF NOT EXISTS spotlight_items (path TEXT PRIMARY KEY)")
    }
}

// MARK: What gets indexed

/// The searchable text of one file, column by column.
public struct SearchDocument: Equatable, Sendable {
    public var path: String
    public var kind: FileKind
    public var date: Date
    public var title: String
    public var body: String
    public var labels: String
    public var people: String
    public var places: String
    public var dates: String
    public var entities: String
    public var topic: String
}

public enum SearchDocuments {
    /// "2023 March Mar 14 March 2023 Tuesday": the ways people say a date.
    public static func dateWords(_ d: Date, calendar: Calendar = .current) -> String {
        let df = DateFormatter()
        df.calendar = calendar
        df.timeZone = calendar.timeZone
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy MMMM MMM d EEEE"
        return df.string(from: d)
    }

    /// File name as words: "2024-03_HDFC-Statement.pdf" → "2024 03 HDFC Statement".
    public static func nameWords(_ name: String) -> String {
        ((name as NSString).deletingPathExtension)
            .replacingOccurrences(of: "[_\\-.]+", with: " ", options: .regularExpression)
    }

    public static func photo(_ f: IndexedFile, labels: [String], text: String, people: [String], place: String?,
                             calendar: Calendar = .current) -> SearchDocument {
        SearchDocument(path: f.path, kind: f.kind, date: f.bestDate,
                       title: nameWords(f.name), body: text,
                       labels: LabelSynonyms.expand(labels).joined(separator: " ") + (f.kind == .video ? " video" : " photo"),
                       people: people.joined(separator: " · "), places: place ?? "",
                       dates: dateWords(f.bestDate, calendar: calendar),
                       entities: f.cameraModel ?? "", topic: "")
    }

    public static func document(_ f: IndexedFile, text: String, entities: [DocumentEntity], linked: [FamilyProfile],
                                analysis: DocumentAnalysis?, calendar: Calendar = .current) -> SearchDocument {
        var title = nameWords(f.name)
        if let s = analysis?.suggestion {
            if let n = s.suggestedName, !n.isEmpty { title += " · " + n }
            if !s.summary.isEmpty { title += " · " + s.summary }
        }
        var people = linked.map(\.name) + linked.flatMap(\.aliases)
        people += entities.filter { $0.kind == .person }.map(\.value)
        let places = entities.filter { $0.kind == .place }.map(\.value)
        let other = entities.filter { $0.kind != .person && $0.kind != .place }.map(\.value)
        let topic = analysis.map { $0.suggestion.topic == Topics.needsYourCall ? "" : $0.suggestion.topic } ?? ""
        return SearchDocument(path: f.path, kind: f.kind, date: f.modified, title: title, body: text,
                              labels: "document " + f.url.pathExtension.lowercased(), people: unique(people).joined(separator: " · "),
                              places: unique(places).joined(separator: " · "),
                              dates: dateWords(f.modified, calendar: calendar),
                              entities: unique(other).joined(separator: " · "), topic: topic)
    }

    static func unique(_ xs: [String]) -> [String] {
        var seen = Set<String>()
        return xs.filter { seen.insert($0.lowercased()).inserted }
    }
}

// MARK: Index store

public struct SearchStore: Sendable {
    public let index: FileIndex
    public init(index: FileIndex) { self.index = index }
    var db: SQLiteDatabase { index.db }

    /// Files whose row is missing or out of date: the file changed or moved, its content was read
    /// again, or it was marked dirty (names, places, family changed).
    static let pendingSQL = """
        FROM files f
        LEFT JOIN search_items s ON s.path = f.path
        LEFT JOIN photo_content pc ON pc.path = f.path
        LEFT JOIN doc_text dt ON dt.path = f.path
        LEFT JOIN doc_analysis da ON da.path = f.path
        WHERE f.kind IN ('photo','video','document') AND (s.path IS NULL OR s.dirty = 1 OR s.source !=
            (f.modified || '|' || COALESCE(pc.analyzed, '') || '|' || COALESCE(dt.analyzed, '') || '|' || COALESCE(da.analyzed_at, '')
             || '|' || COALESCE(da.person_id, '')))
        """

    static let sourceSQL = """
        (f.modified || '|' || COALESCE(pc.analyzed, '') || '|' || COALESCE(dt.analyzed, '') || '|' || COALESCE(da.analyzed_at, '')
         || '|' || COALESCE(da.person_id, '')) AS source
        """

    public func pending(limit: Int) throws -> [(file: IndexedFile, source: String)] {
        try db.query("SELECT f.*, \(Self.sourceSQL) \(Self.pendingSQL) LIMIT ?", [limit])
            .map { (FileIndex.decode($0), $0.string("source") ?? "") }
    }

    public func pendingCount() throws -> Int {
        Int(try db.query("SELECT COUNT(*) AS n \(Self.pendingSQL)").first?.int("n") ?? 0)
    }

    public func count() throws -> Int { Int(try db.query("SELECT COUNT(*) AS n FROM search_items").first?.int("n") ?? 0) }

    public func write(_ d: SearchDocument, source: String) throws {
        try db.transaction {
            let existing = try db.query("SELECT id FROM search_items WHERE path=?", [d.path]).first?.int("id")
            if let id = existing {
                try db.execute("DELETE FROM search_fts WHERE rowid=?", [id])
                try db.execute("UPDATE search_items SET kind=?, date=?, source=?, dirty=0 WHERE id=?",
                               [d.kind.rawValue, d.date, source, id])
                try insertFTS(id, d)
            } else {
                try db.execute("INSERT INTO search_items (path, kind, date, source, dirty) VALUES (?,?,?,?,0)",
                               [d.path, d.kind.rawValue, d.date, source])
                let id = try db.query("SELECT last_insert_rowid() AS id").first?.int("id") ?? 0
                try insertFTS(id, d)
            }
        }
    }

    private func insertFTS(_ id: Int64, _ d: SearchDocument) throws {
        try db.execute("""
            INSERT INTO search_fts (rowid, title, body, labels, people, places, dates, entities, topic)
            VALUES (?,?,?,?,?,?,?,?,?)
            """, [id, d.title, d.body, d.labels, d.people, d.places, d.dates, d.entities, d.topic])
    }

    /// Rows whose file left the index (the delete trigger clears their FTS rows too).
    @discardableResult
    public func removeOrphans() throws -> Int {
        try db.execute("DELETE FROM search_items WHERE path NOT IN (SELECT path FROM files)")
    }

    public func markDirty(paths: [String]) throws {
        try db.transaction {
            for p in paths { try db.execute("UPDATE search_items SET dirty=1 WHERE path=?", [p]) }
        }
    }

    public func markAllDirty(kind: FileKind? = nil) throws {
        if let kind { try db.execute("UPDATE search_items SET dirty=1 WHERE kind=?", [kind.rawValue]) }
        else { try db.execute("UPDATE search_items SET dirty=1") }
    }

    /// Text read from files under these folders is dropped (their names and dates stay searchable).
    public func forgetContent(under folders: [String]) throws {
        for folder in folders {
            let like = (folder.hasSuffix("/") ? folder : folder + "/") + "%"
            try db.execute("DELETE FROM photo_content WHERE path LIKE ?", [like])
            try db.execute("DELETE FROM doc_text WHERE path LIKE ?", [like])
        }
    }

    // MARK: Searching

    public struct Hit: Identifiable, Hashable, Sendable {
        public var id: String { path }
        public let path: String
        public let kind: FileKind
        public let date: Date?
        /// The best matching passage, with matches between `SearchStore.markOpen` and `markClose`.
        public let snippet: String
        public let score: Double
    }

    public static let markOpen = "\u{2}"
    public static let markClose = "\u{3}"

    /// Column weights for bm25: names and people count most, then labels and places, then the body.
    static let weights = "8.0, 1.0, 5.0, 8.0, 5.0, 3.0, 3.0, 4.0"

    public func search(_ f: SearchFilters, limit: Int = 1000, now: Date = Date()) throws -> [Hit] {
        var conditions: [String] = []
        var params: [Any?] = []
        if !f.kinds.isEmpty {
            conditions.append("s.kind IN (" + f.kinds.map { _ in "?" }.joined(separator: ",") + ")")
            params += f.kinds.map(\.rawValue).sorted()
        } else {
            conditions.append("s.kind IN ('photo','video','document')")
        }
        if let from = f.from { conditions.append("s.date >= ?"); params.append(from) }
        if let to = f.to { conditions.append("s.date <= ?"); params.append(to) }
        let rows: [SQLRow]
        if let match = SearchQuery.ftsExpression(f) {
            let sql = """
                SELECT s.path, s.kind, s.date, bm25(search_fts, \(Self.weights)) AS rank,
                       snippet(search_fts, -1, '\(Self.markOpen)', '\(Self.markClose)', '…', 16) AS snip
                FROM search_fts JOIN search_items s ON s.id = search_fts.rowid
                WHERE search_fts MATCH ? AND \(conditions.joined(separator: " AND "))
                ORDER BY rank LIMIT ?
                """
            rows = try db.query(sql, [match] + params + [limit])
        } else if !conditions.isEmpty, f.from != nil || f.to != nil || !f.kinds.isEmpty {
            rows = try db.query("""
                SELECT s.path, s.kind, s.date, 0.0 AS rank, '' AS snip FROM search_items s
                WHERE \(conditions.joined(separator: " AND ")) ORDER BY s.date DESC LIMIT ?
                """, params + [limit])
        } else {
            return []
        }
        let hits = rows.compactMap { r -> Hit? in
            guard let p = r.string("path") else { return nil }
            let date = r.date("date")
            return Hit(path: p, kind: FileKind(rawValue: r.string("kind") ?? "") ?? .other, date: date,
                       snippet: r.string("snip") ?? "", score: Self.score(rank: r.double("rank") ?? 0, date: date, now: now))
        }
        return hits.sorted { $0.score != $1.score ? $0.score > $1.score : ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// Higher is better. bm25 is negative (more negative = better match); newer files get up to
    /// a quarter more, fading over about three years.
    public static func score(rank: Double, date: Date?, now: Date) -> Double {
        let relevance = max(0, -rank)
        let years = max(0, now.timeIntervalSince(date ?? .distantPast) / (365.25 * 86_400))
        let recency = exp(-years / 3)
        return relevance == 0 ? recency : relevance * (1 + 0.25 * recency)
    }
}

// MARK: Background indexer

/// Builds and refreshes search rows from everything the app knows about each file.
public struct SearchIndexer: Sendable {
    public let store: SearchStore
    public var excludedFolders: [String]
    /// Where Spotlight items go (nil: never touched).
    public var spotlight: (any SpotlightIndexing)?
    /// Off: nothing is added and what was added is taken out.
    public var spotlightEnabled: Bool
    /// Put sensitive documents (tax, medical, IDs, ID numbers) in Spotlight too. Off by default.
    public var spotlightIncludesSensitive = false
    /// Grid thumbnails for Spotlight results.
    public var thumbnails: ThumbnailStore?

    public init(store: SearchStore, excludedFolders: [String] = [], spotlight: (any SpotlightIndexing)? = nil,
                spotlightEnabled: Bool = true, thumbnails: ThumbnailStore? = nil) {
        self.store = store
        self.excludedFolders = excludedFolders
        self.spotlight = spotlight
        self.spotlightEnabled = spotlightEnabled
        self.thumbnails = thumbnails
    }

    var index: FileIndex { store.index }

    /// Indexes up to `limit` files that are new or out of date. Returns how many were written.
    @discardableResult
    public func step(limit: Int) throws -> Int {
        try refreshForPeopleChanges()
        try refreshForPhotoChanges()
        let batch = try store.pending(limit: limit)
        guard !batch.isEmpty else {
            try store.removeOrphans()
            try syncSpotlightRemovals()
            return 0
        }
        let paths = batch.map(\.file.path)
        let profiles = (try? index.profiles()) ?? []
        let names = Dictionary(profiles.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let peopleByPhoto = (try? FaceStore(index: index).peopleByPhoto(names: names)) ?? [:]
        let placeNames = (try? PlaceStore(index: index).names()) ?? [:]
        let photoContent = try PhotoContentStore(index: index).content(paths: paths)
        let docs = try DocumentTextStore(index: index).stored(paths: paths)
        let analyses = (try? index.analyses()) ?? [:]
        var spotlightItems: [SpotlightItem] = []
        var keptOut: [String] = []
        for (f, source) in batch {
            let excluded = SearchExclusions.isExcluded(f.path, by: excludedFolders)
            let doc: SearchDocument
            if f.kind == .document {
                let stored = excluded ? nil : docs[f.path]
                let entities = stored?.entities ?? []
                var linked = EntityExtractor.linkedPeople(fileName: f.name, text: stored?.text ?? "", entities: entities, people: profiles)
                if let pid = analyses[f.path]?.personID, let p = profiles.first(where: { $0.id == pid }), !linked.contains(p) {
                    linked.insert(p, at: 0)
                }
                doc = SearchDocuments.document(f, text: stored?.text ?? "", entities: entities, linked: linked,
                                               analysis: analyses[f.path])
            } else {
                let c = excluded ? nil : photoContent[f.path]
                doc = SearchDocuments.photo(f, labels: c?.labels ?? [], text: c?.text ?? "",
                                            people: peopleByPhoto[f.path] ?? [], place: PlaceStore.place(of: f, names: placeNames))
            }
            try store.write(doc, source: source)
            if f.kind == .document, !spotlightIncludesSensitive,
               SpotlightPrivacy.isSensitive(topic: doc.topic, entities: docs[f.path]?.entities ?? []) {
                keptOut.append(f.path)
                continue
            }
            if spotlight != nil && spotlightEnabled {
                let thumb = thumbnails.flatMap { t in t.has(f, size: .grid) ? t.url(for: f, size: .grid) : nil }
                spotlightItems.append(SpotlightItem.make(doc, file: f, thumbnail: thumb))
            }
        }
        if let spotlight, !keptOut.isEmpty {
            // Became sensitive (or the setting changed): take it out if it was in Spotlight.
            let marks = Array(repeating: "?", count: keptOut.count).joined(separator: ",")
            let had = try index.db.query("SELECT path FROM spotlight_items WHERE path IN (\(marks))", keptOut).compactMap { $0.string("path") }
            if !had.isEmpty {
                try spotlight.remove(ids: had)
                try index.db.transaction { for p in had { try index.db.execute("DELETE FROM spotlight_items WHERE path=?", [p]) } }
            }
        }
        if let spotlight, spotlightEnabled, !spotlightItems.isEmpty {
            try spotlight.index(spotlightItems)
            try index.db.transaction {
                for i in spotlightItems { try index.db.execute("INSERT OR IGNORE INTO spotlight_items (path) VALUES (?)", [i.id]) }
            }
        }
        return batch.count
    }

    /// Files that left the search index leave Spotlight. With Spotlight off, everything is taken out.
    func syncSpotlightRemovals() throws {
        let db = index.db
        guard let spotlight else { return }
        guard spotlightEnabled else {
            let had = try db.query("SELECT COUNT(*) AS n FROM spotlight_items").first?.int("n") ?? 0
            if had > 0 { try SpotlightSync.removeAll(db: db, from: spotlight) }
            return
        }
        let gone = try db.query("SELECT path FROM spotlight_items WHERE path NOT IN (SELECT path FROM search_items)")
            .compactMap { $0.string("path") }
        guard !gone.isEmpty else { return }
        try spotlight.remove(ids: gone)
        try db.transaction { for p in gone { try db.execute("DELETE FROM spotlight_items WHERE path=?", [p]) } }
    }

    /// Family names or nicknames changed: every document and photo row is rebuilt.
    func refreshForPeopleChanges() throws {
        let version = String(index.peopleVersion)
        guard index.meta("search_people_version") != version else { return }
        try store.markAllDirty()
        try index.setMeta("search_people_version", version)
    }

    /// Faces were named, merged or left out, or places were named: photo rows are rebuilt.
    func refreshForPhotoChanges() throws {
        let sig = try Self.photoSignature(index.db)
        guard index.meta("search_photo_signature") != sig else { return }
        if index.meta("search_photo_signature") != nil {
            try store.markAllDirty(kind: .photo)
            try store.markAllDirty(kind: .video)
        }
        try index.setMeta("search_photo_signature", sig)
    }

    static func photoSignature(_ db: SQLiteDatabase) throws -> String {
        let a = try db.query("SELECT COUNT(*) AS n, TOTAL(person_id) AS t FROM face_people").first
        let b = try db.query("SELECT COUNT(*) AS n FROM face_exclusions").first
        let c = try db.query("SELECT COUNT(*) AS n, TOTAL(length(name)) AS t FROM places WHERE name IS NOT NULL").first
        let d = try db.query("SELECT COUNT(*) AS n FROM faces").first
        // New faces join named groups too; counted in thousands so a face scan doesn't rebuild rows constantly.
        return [a?.int("n") ?? 0, Int64(a?.double("t") ?? 0), b?.int("n") ?? 0, c?.int("n") ?? 0,
                Int64(c?.double("t") ?? 0), (d?.int("n") ?? 0) / 1000].map(String.init).joined(separator: ",")
    }
}
