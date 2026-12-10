import Foundation

/// One photo or video in the Apple Photos library, as Hearthbox knows it: read-only facts
/// copied from PhotoKit. The Photos library itself is never changed.
public struct ApplePhotoAsset: Identifiable, Hashable, Sendable {
    /// PhotoKit's local identifier.
    public var id: String
    public var created: Date?
    public var latitude: Double?
    public var longitude: Double?
    public var isVideo: Bool
    public var favorite: Bool
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// Bytes of the original, when PhotoKit knows (0 otherwise).
    public var size: Int64
    /// Perceptual hash of the local thumbnail, for "already in Photos" (nil until computed).
    public var perceptualHash: UInt64?
    /// Duration in seconds for videos.
    public var duration: Double

    public init(id: String, created: Date?, latitude: Double? = nil, longitude: Double? = nil, isVideo: Bool = false,
                favorite: Bool = false, pixelWidth: Int = 0, pixelHeight: Int = 0, size: Int64 = 0,
                perceptualHash: UInt64? = nil, duration: Double = 0) {
        self.id = id
        self.created = created
        self.latitude = latitude
        self.longitude = longitude
        self.isVideo = isVideo
        self.favorite = favorite
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.size = size
        self.perceptualHash = perceptualHash
        self.duration = duration
    }

    public var hasLocation: Bool { latitude != nil && longitude != nil }
    public var bestDate: Date { created ?? .distantPast }

    /// A stand-in path used where views key items by path ("applephotos:<id>"); never a real file.
    public var pseudoPath: String { ApplePhotoAsset.pathPrefix + id }
    public static let pathPrefix = "applephotos:"
}

/// The `apple_photos` table: a separate source, never mixed into `files` (nothing can try to
/// move, back up or rename an Apple Photos item).
public struct ApplePhotosStore: Sendable {
    public let index: FileIndex
    public init(index: FileIndex) { self.index = index }

    var db: SQLiteDatabase { index.db }

    /// Adds or updates assets. A known asset keeps its hash unless its size or date changed.
    public func save(_ assets: [ApplePhotoAsset], seen: Date = Date()) throws {
        try db.transaction {
            for a in assets {
                try db.execute("""
                    INSERT INTO apple_photos (local_id, created, lat, lon, video, favorite, width, height, size, duration, seen)
                    VALUES (?,?,?,?,?,?,?,?,?,?,?)
                    ON CONFLICT(local_id) DO UPDATE SET
                        phash = CASE WHEN apple_photos.width = excluded.width AND apple_photos.height = excluded.height
                                      AND IFNULL(apple_photos.created, 0) = IFNULL(excluded.created, 0) THEN apple_photos.phash ELSE NULL END,
                        created=excluded.created, lat=excluded.lat, lon=excluded.lon, video=excluded.video,
                        favorite=excluded.favorite, width=excluded.width, height=excluded.height,
                        size=CASE WHEN excluded.size > 0 THEN excluded.size ELSE apple_photos.size END,
                        duration=excluded.duration, seen=excluded.seen
                    """, [a.id, a.created, a.latitude, a.longitude, a.isVideo ? 1 : 0, a.favorite ? 1 : 0, a.pixelWidth,
                          a.pixelHeight, a.size, a.duration, seen])
            }
        }
    }

    /// Drops assets not seen since `before` (deleted in Photos). Returns how many.
    @discardableResult
    public func removeUnseen(before: Date) throws -> Int {
        try db.execute("DELETE FROM apple_photos WHERE seen < ?", [before])
    }

    /// Forgets the whole Photos library (the user turned it off).
    public func removeAll() throws { try db.execute("DELETE FROM apple_photos") }

    public func all() throws -> [ApplePhotoAsset] {
        try db.query("SELECT * FROM apple_photos ORDER BY created").map(Self.decode)
    }

    public func count() throws -> Int {
        Int(try db.query("SELECT COUNT(*) AS n FROM apple_photos").first?.int("n") ?? 0)
    }

    /// Photos (not videos) whose thumbnail hash is not computed yet.
    public func needingHash(limit: Int) throws -> [String] {
        try db.query("SELECT local_id FROM apple_photos WHERE phash IS NULL AND video = 0 AND hash_failed = 0 LIMIT ?", [limit])
            .compactMap { $0.string("local_id") }
    }

    public func pendingHashCount() throws -> Int {
        Int(try db.query("SELECT COUNT(*) AS n FROM apple_photos WHERE phash IS NULL AND video = 0 AND hash_failed = 0").first?.int("n") ?? 0)
    }

    /// Saves a hash, or marks the asset as not hashable now (no local thumbnail: only in iCloud).
    public func setHash(_ hash: UInt64?, for id: String) throws {
        if let hash {
            try db.execute("UPDATE apple_photos SET phash=? WHERE local_id=?", [Int64(bitPattern: hash), id])
        } else {
            try db.execute("UPDATE apple_photos SET hash_failed=1 WHERE local_id=?", [id])
        }
    }

    static func decode(_ r: SQLRow) -> ApplePhotoAsset {
        ApplePhotoAsset(id: r.string("local_id") ?? "", created: r.date("created"), latitude: r.double("lat"),
                        longitude: r.double("lon"), isVideo: (r.int("video") ?? 0) != 0, favorite: (r.int("favorite") ?? 0) != 0,
                        pixelWidth: Int(r.int("width") ?? 0), pixelHeight: Int(r.int("height") ?? 0), size: r.int("size") ?? 0,
                        perceptualHash: r.int("phash").map { UInt64(bitPattern: $0) }, duration: r.double("duration") ?? 0)
    }
}

/// A loose photo in a folder that is also in the Apple Photos library.
public struct AlreadyInPhotos: Identifiable, Hashable, Sendable {
    public var id: String { file.path }
    public var file: IndexedFile
    public var assetID: String
}

public enum ApplePhotosMatching {
    /// The capture date must agree within this many seconds (time zones aside, Photos keeps the original's date).
    public static let dateTolerance: TimeInterval = 2
    /// Thumbnail and file hashes are made from different sizes of the same picture: a little slack.
    public static let maxHashDistance = 10

    /// Folder photos that are also in Photos: same capture date (±2 s), same pixel size (either
    /// orientation) and a near-identical picture (perceptual hash). All three must agree.
    public static func alreadyInPhotos(_ files: [IndexedFile], assets: [ApplePhotoAsset]) -> [AlreadyInPhotos] {
        // Bucket assets by capture second so each file looks at a handful.
        var bySecond: [Int64: [ApplePhotoAsset]] = [:]
        for a in assets where !a.isVideo {
            guard let d = a.created, a.perceptualHash != nil else { continue }
            bySecond[Int64(d.timeIntervalSince1970.rounded(.down)), default: []].append(a)
        }
        var out: [AlreadyInPhotos] = []
        for f in files where f.kind == .photo {
            guard let captured = f.captured, let fw = f.pixelWidth, let fh = f.pixelHeight, let fhash = f.perceptualHash else { continue }
            let s = Int64(captured.timeIntervalSince1970.rounded(.down))
            let tol = Int64(dateTolerance)
            let candidates = (s - tol...s + tol).flatMap { bySecond[$0] ?? [] }
            let match = candidates.first { a in
                guard let d = a.created, abs(d.timeIntervalSince(captured)) <= dateTolerance, let ah = a.perceptualHash else { return false }
                let sameSize = (a.pixelWidth == fw && a.pixelHeight == fh) || (a.pixelWidth == fh && a.pixelHeight == fw)
                return sameSize && (ah ^ fhash).nonzeroBitCount <= maxHashDistance
            }
            if let match { out.append(AlreadyInPhotos(file: f, assetID: match.id)) }
        }
        return out.sorted { $0.file.path < $1.file.path }
    }

    /// Whether an asset fits a search: kinds, the date range, places (by name) and words (a
    /// place name, "favorite", "video"). A search for plain words with nothing to match finds nothing.
    public static func matches(_ a: ApplePhotoAsset, _ f: SearchFilters, placeName: String?) -> Bool {
        if !f.kinds.isEmpty && !f.kinds.contains(a.isVideo ? .video : .photo) { return false }
        if !f.people.isEmpty || !f.topics.isEmpty { return false }
        if let from = f.from, a.bestDate < from { return false }
        if let to = f.to, a.bestDate > to { return false }
        if !f.places.isEmpty {
            guard let p = placeName?.lowercased(), f.places.contains(where: { p.contains($0.lowercased()) }) else { return false }
        }
        for w in f.words {
            let w = w.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if ["favorite", "favorites", "favourite", "favourites"].contains(w) { if !a.favorite { return false }; continue }
            if ["video", "videos"].contains(w) { if !a.isVideo { return false }; continue }
            if ["photo", "photos"].contains(w) { if a.isVideo { return false }; continue }
            guard let p = placeName?.lowercased(), p.contains(w) else { return false }
        }
        // Something must narrow it down, or every asset would match.
        return f.from != nil || f.to != nil || !f.places.isEmpty || !f.words.isEmpty || !f.kinds.isEmpty
    }
}
