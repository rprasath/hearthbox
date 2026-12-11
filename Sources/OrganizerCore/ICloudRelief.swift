import CoreGraphics
import Foundation

extension FileIndex {
    func migrateToVersion13() throws {
        // What iCloud relief knows about each Apple Photos item: its original's size and what the
        // on-device analysis of its local thumbnail found.
        try db.execute("""
            CREATE TABLE IF NOT EXISTS relief_facts (
                asset_id TEXT PRIMARY KEY, size INTEGER, filename TEXT, analyzed REAL, faces INTEGER, family_faces INTEGER,
                sharpness REAL, eyes_closed INTEGER, is_document INTEGER)
            """)
        // Items exported from Photos into the library's "Archive from iCloud" folder, and what happened next.
        try db.execute("""
            CREATE TABLE IF NOT EXISTS icloud_archive (
                asset_id TEXT PRIMARY KEY, files TEXT NOT NULL, archived_at REAL NOT NULL,
                album_at REAL, removed_at REAL)
            """)
    }
}

/// One Apple Photos item as iCloud relief sees it: PhotoKit facts plus (optionally) the
/// on-device analysis of its local thumbnail.
public struct ReliefAsset: Sendable, Hashable, Identifiable {
    public var id: String
    public var created: Date?
    public var isVideo: Bool
    public var size: Int64
    public var duration: Double
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var favorite: Bool
    public var filename: String
    public var isScreenshot: Bool
    public var isScreenRecording: Bool
    public var burstID: String?
    public var hasLocation: Bool
    public var perceptualHash: UInt64?
    public var analysis: ReliefAnalysis?

    public init(id: String, created: Date?, isVideo: Bool = false, size: Int64 = 0, duration: Double = 0, pixelWidth: Int = 0,
                pixelHeight: Int = 0, favorite: Bool = false, filename: String = "", isScreenshot: Bool = false,
                isScreenRecording: Bool = false, burstID: String? = nil, hasLocation: Bool = false,
                perceptualHash: UInt64? = nil, analysis: ReliefAnalysis? = nil) {
        self.id = id; self.created = created; self.isVideo = isVideo; self.size = size; self.duration = duration
        self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight; self.favorite = favorite; self.filename = filename
        self.isScreenshot = isScreenshot; self.isScreenRecording = isScreenRecording; self.burstID = burstID
        self.hasLocation = hasLocation; self.perceptualHash = perceptualHash; self.analysis = analysis
    }

    public var pixels: Int { pixelWidth * pixelHeight }
    public var aspect: Double { pixelHeight == 0 ? 0 : Double(pixelWidth) / Double(pixelHeight) }
}

/// What the analysis of a local thumbnail found (no download from iCloud).
public struct ReliefAnalysis: Sendable, Hashable {
    public var faces: Int
    /// Faces that look like a named family member; nil when no family faces are known yet.
    public var familyFaces: Int?
    public var sharpness: Double
    public var eyesClosed: Int
    /// A receipt, bill or ID: a document shape with lines of text.
    public var isDocument: Bool
    public init(faces: Int = 0, familyFaces: Int? = nil, sharpness: Double = 0, eyesClosed: Int = 0, isDocument: Bool = false) {
        self.faces = faces; self.familyFaces = familyFaces; self.sharpness = sharpness; self.eyesClosed = eyesClosed; self.isDocument = isDocument
    }
}

public enum ReliefCategory: String, CaseIterable, Sendable, Identifiable {
    case largeOldVideos, similarShots, screenshots, duplicates, forwarded, otherPeople, receipts, driveInLibrary
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .largeOldVideos: "Large old videos"
        case .similarShots: "Bursts and similar shots"
        case .screenshots: "Old screenshots and screen recordings"
        case .duplicates: "Exact duplicates and lower-resolution copies"
        case .forwarded: "Forwarded or saved images"
        case .otherPeople: "Photos of other people"
        case .receipts: "Photos of receipts, bills and IDs"
        case .driveInLibrary: "iCloud Drive files already in your library"
        }
    }

    public var detail: String {
        switch self {
        case .largeOldVideos: "Archived in full quality to your library, then removed from iCloud."
        case .similarShots: "The sharpest one with everyone's eyes open stays in Photos."
        case .screenshots: "Older than the age you set."
        case .duplicates: "The best copy (most pixels) stays in Photos."
        case .forwarded: "WhatsApp and web images without a camera. Look through them first."
        case .otherPeople: "No family member found in them. Look through them first."
        case .receipts: "Can also be filed into Documents as a PDF."
        case .driveInLibrary: "Each has two checked copies already, in the library and the backup pool."
        }
    }

    /// Ticked when the screen opens.
    public var onByDefault: Bool { [.largeOldVideos, .similarShots, .screenshots, .duplicates].contains(self) }
    /// Never ticked for you: you look through these first.
    public var reviewOnly: Bool { [.forwarded, .otherPeople].contains(self) }
}

public struct ReliefItem: Sendable, Hashable, Identifiable {
    /// The Photos identifier, or the file path for iCloud Drive.
    public let id: String
    public let category: ReliefCategory
    public let size: Int64
    public let date: Date?
    public let name: String
    public let isVideo: Bool
    public let reason: String
    /// For similar shots and duplicates: the one that stays.
    public let keptID: String?
    public var isDriveFile: Bool { category == .driveInLibrary }
}

public struct ReliefSettings: Codable, Equatable, Sendable {
    public var videoMinMB = 200
    public var videoMinAgeDays = 365
    public var screenshotAgeDays = 90
    /// Only add archived items to the "Hearthbox: archived" album; you delete them in Photos yourself.
    public var onlyFillAlbum = true
    /// Offer a 1080p HEVC "lighter copy" for family videos.
    public var lighterCopies = false
    /// The last monthly suggestion.
    public var lastSuggestion: Date?
    public init() {}
}

public enum ICloudRelief {
    public static let albumName = "Hearthbox: archived"
    public static let archiveFolder = "Archive from iCloud"

    /// Sorts Photos items (and iCloud Drive files) into categories. Each item lands in one category,
    /// checked in this order: duplicates, screenshots, similar shots, large old videos, receipts,
    /// forwarded, other people. Favorites are left out except for large videos (which are archived
    /// in full quality anyway).
    public static func candidates(_ assets: [ReliefAsset], driveFiles: [IndexedFile] = [], copiesOutside: [String: Int] = [:],
                                  settings: ReliefSettings = ReliefSettings(), now: Date = Date()) -> [ReliefCategory: [ReliefItem]] {
        var out: [ReliefCategory: [ReliefItem]] = [:]
        var used = Set<String>()
        func add(_ a: ReliefAsset, _ c: ReliefCategory, _ reason: String, kept: String? = nil) {
            guard used.insert(a.id).inserted else { return }
            out[c, default: []].append(ReliefItem(id: a.id, category: c, size: a.size, date: a.created, name: a.filename,
                                                  isVideo: a.isVideo, reason: reason, keptID: kept))
        }
        let photos = assets.filter { !$0.isVideo }

        // Exact duplicates and lower-resolution copies: same picture (hash within 2 bits, same shape).
        for group in similarGroups(photos.filter { $0.perceptualHash != nil }, maxBits: 2, maxSeconds: nil) {
            let ranked = group.sorted { ($0.favorite ? 1 : 0, $0.pixels, $0.size) > ($1.favorite ? 1 : 0, $1.pixels, $1.size) }
            let best = ranked[0]
            for a in ranked.dropFirst() where !a.favorite {
                add(a, .duplicates, a.pixels < best.pixels ? "Lower-resolution copy" : "Exact duplicate", kept: best.id)
            }
        }
        // Screenshots and screen recordings.
        let shotAge = now.addingTimeInterval(-Double(settings.screenshotAgeDays) * 86_400)
        for a in assets where (a.isScreenshot || a.isScreenRecording) && !a.favorite && (a.created ?? now) < shotAge {
            add(a, .screenshots, a.isScreenRecording ? "Screen recording" : "Screenshot")
        }
        // Bursts and similar shots: keep the best by the shot scorer.
        var groups: [[ReliefAsset]] = Dictionary(grouping: photos.filter { $0.burstID != nil }, by: { $0.burstID! }).values.filter { $0.count > 1 }
        let inBursts = Set(groups.flatMap { $0.map(\.id) })
        groups += similarGroups(photos.filter { !inBursts.contains($0.id) }, maxBits: 12, maxSeconds: 5)
        for group in groups {
            let left = group.filter { !used.contains($0.id) }
            guard left.count > 1 else { continue }
            let scores = left.map { a in
                ShotScore(path: a.id, analysis: ShotAnalysis(sharpness: a.analysis?.sharpness ?? 0, faces: a.analysis?.faces ?? 0,
                                                             eyesClosed: Array(repeating: .zero, count: a.analysis?.eyesClosed ?? 0)))
            }
            let ranked = ShotRanking.rank(scores, pixels: Dictionary(left.map { ($0.id, $0.pixels) }, uniquingKeysWith: { a, _ in a }))
            guard let best = ranked.first else { continue }
            let byID = Dictionary(left.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            // A favorite in the group stays too.
            for r in ranked.dropFirst() { if let a = byID[r.path], !a.favorite { add(a, .similarShots, r.reasonText, kept: best.path) } }
        }
        // Large old videos.
        let videoAge = now.addingTimeInterval(-Double(settings.videoMinAgeDays) * 86_400)
        for a in assets where a.isVideo && a.size >= Int64(settings.videoMinMB) * 1_000_000 && (a.created ?? now) < videoAge {
            add(a, .largeOldVideos, ByteCountFormatter.string(fromByteCount: a.size, countStyle: .file) + (a.favorite ? " · favorite" : ""))
        }
        for a in photos where !a.favorite && a.analysis?.isDocument == true { add(a, .receipts, "Looks like a receipt, bill or ID") }
        for a in photos where !a.favorite && looksForwarded(a) { add(a, .forwarded, "No camera; looks saved or forwarded") }
        for a in photos where !a.favorite {
            if let an = a.analysis, an.faces > 0, an.familyFaces == 0 { add(a, .otherPeople, an.faces == 1 ? "1 person, not family" : "\(an.faces) people, none family") }
        }
        // iCloud Drive files with two checked copies elsewhere (library + pool).
        for f in driveFiles where !f.sha256.isEmpty && (copiesOutside[f.sha256] ?? 0) >= 2 {
            out[.driveInLibrary, default: []].append(ReliefItem(id: f.path, category: .driveInLibrary, size: f.size, date: f.modified,
                                                                name: f.name, isVideo: f.kind == .video, reason: "In the library and the backup pool", keptID: nil))
        }
        return out.mapValues { $0.sorted { $0.size > $1.size } }
    }

    /// Groups pictures that look the same (perceptual hash within `maxBits`, same shape) and, when
    /// `maxSeconds` is set, were taken within that many seconds of each other.
    static func similarGroups(_ photos: [ReliefAsset], maxBits: Int, maxSeconds: Double?) -> [[ReliefAsset]] {
        var groups: [[ReliefAsset]] = []
        if let maxSeconds {
            let sorted = photos.filter { $0.created != nil }.sorted { $0.created! < $1.created! }
            var current: [ReliefAsset] = []
            for a in sorted {
                if let last = current.last, a.created!.timeIntervalSince(last.created!) <= maxSeconds, alike(a, last, maxBits: maxBits) {
                    current.append(a)
                } else {
                    if current.count > 1 { groups.append(current) }
                    current = [a]
                }
            }
            if current.count > 1 { groups.append(current) }
            return groups
        }
        // Exact-ish: bucket by hash, then compare within shape buckets.
        var remaining = photos
        while let first = remaining.first {
            remaining.removeFirst()
            var g = [first]
            remaining.removeAll { a in
                if alike(a, first, maxBits: maxBits) { g.append(a); return true }
                return false
            }
            if g.count > 1 { groups.append(g) }
        }
        return groups
    }

    static func alike(_ a: ReliefAsset, _ b: ReliefAsset, maxBits: Int) -> Bool {
        guard abs(a.aspect - b.aspect) < 0.02 else { return false }
        guard let ha = a.perceptualHash, let hb = b.perceptualHash else { return a.pixels == b.pixels && maxBits > 2 }
        return (ha ^ hb).nonzeroBitCount <= maxBits
    }

    static let forwardedPatterns = [#"^IMG-\d{8}-WA\d+"#, #"(?i)whatsapp"#, #"-WA\d{4}"#, #"(?i)^(signal|telegram)-"#,
                                    #"(?i)^image\d*\.(jpe?g|png|gif|webp)$"#, #"^\d{13,}\.(jpe?g|png)$"#, #"(?i)^(download|images?)(\s*\(\d+\))?\.(jpe?g|png|webp)$"#]

    /// A messaging-app or web name, or no location and no camera-style name on a small picture.
    public static func looksForwarded(_ a: ReliefAsset) -> Bool {
        let n = a.filename
        guard !n.isEmpty else { return false }
        if forwardedPatterns.contains(where: { n.range(of: $0, options: .regularExpression) != nil }) { return true }
        let cameraName = n.range(of: #"^(IMG_|DSC|PXL_|DJI_|GOPR|MVI_|P\d{7}|\d{8}_\d{6})"#, options: .regularExpression) != nil
        return !cameraName && !a.hasLocation && !a.isScreenshot && max(a.pixelWidth, a.pixelHeight) > 0 && max(a.pixelWidth, a.pixelHeight) <= 1600
    }

    public static func total(_ items: [ReliefItem]) -> Int64 { items.reduce(0) { $0 + $1.size } }
}

/// Cached facts per Photos item (size and name need a PhotoKit resource lookup; analysis needs Vision).
public struct ReliefFactsStore: Sendable {
    public let index: FileIndex
    public init(index: FileIndex) { self.index = index }

    public struct Facts: Sendable, Equatable {
        public var size: Int64?
        public var filename: String?
        public var analysis: ReliefAnalysis?
    }

    public func all() throws -> [String: Facts] {
        var out: [String: Facts] = [:]
        for r in try index.db.query("SELECT * FROM relief_facts") {
            guard let id = r.string("asset_id") else { continue }
            var f = Facts(size: r.int("size"), filename: r.string("filename"))
            if r.double("analyzed") != nil {
                f.analysis = ReliefAnalysis(faces: Int(r.int("faces") ?? 0), familyFaces: r.int("family_faces").map { Int($0) },
                                            sharpness: r.double("sharpness") ?? 0, eyesClosed: Int(r.int("eyes_closed") ?? 0), isDocument: (r.int("is_document") ?? 0) != 0)
            }
            out[id] = f
        }
        return out
    }

    public func setResource(_ id: String, size: Int64, filename: String) throws {
        try index.db.execute("INSERT INTO relief_facts (asset_id, size, filename) VALUES (?,?,?) ON CONFLICT(asset_id) DO UPDATE SET size=excluded.size, filename=excluded.filename",
                             [id, size, filename])
    }

    public func setAnalysis(_ id: String, _ a: ReliefAnalysis) throws {
        try index.db.execute("""
            INSERT INTO relief_facts (asset_id, analyzed, faces, family_faces, sharpness, eyes_closed, is_document) VALUES (?,?,?,?,?,?,?)
            ON CONFLICT(asset_id) DO UPDATE SET analyzed=excluded.analyzed, faces=excluded.faces, family_faces=excluded.family_faces,
            sharpness=excluded.sharpness, eyes_closed=excluded.eyes_closed, is_document=excluded.is_document
            """, [id, Date(), a.faces, a.familyFaces, a.sharpness, a.eyesClosed, a.isDocument ? 1 : 0])
    }
}

// MARK: Archive and remove

/// What iCloud relief needs from Photos. The app's PhotoKit version is the real one; tests use a fake.
/// Only archive, album and delete calls change anything, and each runs only on the user's click.
public protocol PhotoLibraryWriting: Sendable {
    /// Downloads (if needed) and writes the original, its Live Photo video and the edited version, if any, into `dir`.
    func exportOriginals(_ id: String, to dir: URL) async throws -> [URL]
    func info(_ id: String) -> ArchiveSidecar?
    func addToAlbum(_ ids: [String], named: String) async throws
    /// Shows Apple's own confirmation; false when the user cancels it.
    func delete(_ ids: [String]) async throws -> Bool
    /// A new video item from `url` with the original's date, location and favorite.
    func createVideo(from url: URL, like original: String) async throws -> String
}

/// The JSON written next to each archived item.
public struct ArchiveSidecar: Codable, Equatable, Sendable {
    public var originalFilename: String
    public var date: Date?
    public var latitude: Double?
    public var longitude: Double?
    public var favorite: Bool
    public var albums: [String]
    public var photosID: String
    public init(originalFilename: String, date: Date?, latitude: Double? = nil, longitude: Double? = nil, favorite: Bool = false,
                albums: [String] = [], photosID: String) {
        self.originalFilename = originalFilename; self.date = date; self.latitude = latitude; self.longitude = longitude
        self.favorite = favorite; self.albums = albums; self.photosID = photosID
    }
}

public struct ArchivedItem: Sendable, Equatable {
    public let assetID: String
    /// The archived files and their fingerprints.
    public let files: [String: String]
    public let archivedAt: Date
    public let albumAt: Date?
    public let removedAt: Date?
}

public enum ArchiveError: Error, Equatable {
    case notEnoughSpace(needed: Int64, free: Int64)
    case nothingExported
}

public struct ReliefArchive: Sendable {
    public let index: FileIndex
    public let libraryRoot: String
    /// Since 1.1: videos are archived into the Videos base, photos into the Photos base.
    public let videoRoot: String
    public init(index: FileIndex, libraryRoot: String) { self.index = index; self.libraryRoot = libraryRoot; self.videoRoot = libraryRoot }
    public init(index: FileIndex, photoRoot: String, videoRoot: String?) {
        self.index = index; self.libraryRoot = photoRoot; self.videoRoot = videoRoot ?? photoRoot
    }

    public var archiveRoot: String { libraryRoot + "/" + ICloudRelief.archiveFolder }
    public func archiveRoot(isVideo: Bool) -> String { (isVideo ? videoRoot : libraryRoot) + "/" + ICloudRelief.archiveFolder }

    public func archived() throws -> [String: ArchivedItem] {
        var out: [String: ArchivedItem] = [:]
        for r in try index.db.query("SELECT * FROM icloud_archive") {
            guard let id = r.string("asset_id"), let json = r.string("files"),
                  let files = try? JSONDecoder().decode([String: String].self, from: Data(json.utf8)) else { continue }
            out[id] = ArchivedItem(assetID: id, files: files, archivedAt: r.date("archived_at") ?? .distantPast,
                                   albumAt: r.date("album_at"), removedAt: r.date("removed_at"))
        }
        return out
    }

    public struct ArchiveReport: Equatable, Sendable {
        public var archived = 0
        public var bytes: Int64 = 0
        public var failed: [String] = []
    }

    /// Exports each item's original (plus Live Photo video and edits) to "Archive from iCloud/<year>/"
    /// with a sidecar JSON, checks every file, and records it. Refuses when the library's disk lacks room.
    /// `videoFreeBytes`: free space where videos go, when that is another drive.
    public func archive(_ items: [ReliefAsset], access: PhotoLibraryWriting, freeBytes: Int64, videoFreeBytes: Int64? = nil,
                        reserve: Int64 = 2_000_000_000,
                        progress: (@Sendable (Int, Int) -> Void)? = nil, isCancelled: @Sendable () -> Bool = { false }) async throws -> ArchiveReport {
        let done = try archived()
        let todo = items.filter { done[$0.id] == nil }
        if let vf = videoFreeBytes {
            let photos = todo.filter { !$0.isVideo }.reduce(Int64(0)) { $0 + $1.size }
            let videos = todo.filter(\.isVideo).reduce(Int64(0)) { $0 + $1.size }
            guard photos + reserve <= freeBytes else { throw ArchiveError.notEnoughSpace(needed: photos + reserve, free: freeBytes) }
            guard videos == 0 || videos + reserve <= vf else { throw ArchiveError.notEnoughSpace(needed: videos + reserve, free: vf) }
        } else {
            let needed = todo.reduce(Int64(0)) { $0 + $1.size }
            guard needed + reserve <= freeBytes else { throw ArchiveError.notEnoughSpace(needed: needed + reserve, free: freeBytes) }
        }
        var rep = ArchiveReport()
        let fm = FileManager.default
        let cal = Calendar(identifier: .gregorian)
        for (i, a) in todo.enumerated() {
            if isCancelled() { break }
            progress?(i + 1, todo.count)
            let year = a.created.map { String(cal.component(.year, from: $0)) } ?? "Undated"
            let dir = archiveRoot(isVideo: a.isVideo) + "/" + year
            let tmp = URL(fileURLWithPath: dir + "/.organizer-partial-" + UUID().uuidString)
            do {
                try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
                defer { try? fm.removeItem(at: tmp) }
                let urls = try await access.exportOriginals(a.id, to: tmp)
                guard !urls.isEmpty else { throw ArchiveError.nothingExported }
                var files: [String: String] = [:]
                var taken = Set<String>()
                for u in urls {
                    let sha = try Fingerprint.sha256(of: u)
                    let dest = FileMover.freePath(dir + "/" + u.lastPathComponent, taken: taken)
                    taken.insert(dest)
                    try fm.moveItem(atPath: u.path, toPath: dest)
                    // Checked again in its place.
                    guard try Fingerprint.sha256(of: URL(fileURLWithPath: dest)) == sha else { throw CocoaError(.fileWriteUnknown) }
                    files[dest] = sha
                    rep.bytes += Int64((try? fm.attributesOfItem(atPath: dest)[.size] as? NSNumber)??.int64Value ?? 0)
                }
                let primary = files.keys.sorted().first!
                var sidecar = access.info(a.id) ?? ArchiveSidecar(originalFilename: a.filename, date: a.created, favorite: a.favorite, photosID: a.id)
                sidecar.photosID = a.id
                let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
                try enc.encode(sidecar).write(to: URL(fileURLWithPath: (primary as NSString).deletingPathExtension + ".json"))
                let json = String(decoding: try JSONEncoder().encode(files), as: UTF8.self)
                try index.db.execute("INSERT OR REPLACE INTO icloud_archive (asset_id, files, archived_at) VALUES (?,?,?)", [a.id, json, Date()])
                rep.archived += 1
            } catch let e as ArchiveError where e == .nothingExported {
                rep.failed.append(a.id)
            } catch {
                rep.failed.append(a.id)
            }
        }
        return rep
    }

    /// Items whose every archived file is still in the library unchanged and has a checked copy on a
    /// pool drive: two verified copies. Only these can be removed from Photos.
    public func removable(_ ids: [String], poolCopies: [String: Int]) throws -> [String] {
        let done = try archived()
        return ids.filter { id in
            guard let a = done[id], a.removedAt == nil, !a.files.isEmpty else { return false }
            return a.files.allSatisfy { path, sha in
                FileManager.default.fileExists(atPath: path) && (poolCopies[sha] ?? 0) >= 1
                    && (try? Fingerprint.sha256(of: URL(fileURLWithPath: path))) == sha
            }
        }
    }

    public struct RemoveReport: Equatable, Sendable {
        public var inAlbum = 0
        public var removed = 0
        /// Not removed: fewer than two verified copies.
        public var notSafe: [String] = []
        public var cancelled = false
    }

    /// Adds the safe items to the "Hearthbox: archived" album and, unless `onlyAlbum`, asks Photos to
    /// delete them (Apple shows its own confirmation; Recently Deleted keeps them 30 days).
    public func remove(_ ids: [String], poolCopies: [String: Int], access: PhotoLibraryWriting, onlyAlbum: Bool) async throws -> RemoveReport {
        var rep = RemoveReport()
        let safe = try removable(ids, poolCopies: poolCopies)
        rep.notSafe = ids.filter { !safe.contains($0) }
        guard !safe.isEmpty else { return rep }
        try await access.addToAlbum(safe, named: ICloudRelief.albumName)
        for id in safe { try index.db.execute("UPDATE icloud_archive SET album_at=? WHERE asset_id=?", [Date(), id]) }
        rep.inAlbum = safe.count
        guard !onlyAlbum else { return rep }
        if try await access.delete(safe) {
            for id in safe { try index.db.execute("UPDATE icloud_archive SET removed_at=? WHERE asset_id=?", [Date(), id]) }
            rep.removed = safe.count
        } else {
            rep.cancelled = true
        }
        return rep
    }

    /// Lighter copy of a family video: only once its original is archived with two copies. The
    /// transcoded file becomes a new Photos item with the original's date, location and favorite;
    /// the original is then removed like any archived item (album, or Photos' own confirmation).
    public func lighterCopy(_ id: String, poolCopies: [String: Int], access: PhotoLibraryWriting,
                            transcode: (URL, URL) async throws -> Void) async throws -> String? {
        guard try removable([id], poolCopies: poolCopies) == [id], let a = try archived()[id],
              let original = a.files.keys.first(where: { ["mov", "mp4", "m4v"].contains(($0 as NSString).pathExtension.lowercased()) }) else { return nil }
        let out = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("hearthbox-lighter-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: out) }
        try await transcode(URL(fileURLWithPath: original), out)
        return try await access.createVideo(from: out, like: id)
    }
}

/// iCloud Drive files that already have two checked copies elsewhere go to the Trash, journaled in
/// History (Undo puts them back).
public enum ICloudDriveRelief {
    public static func trash(_ items: [ReliefItem], files: [IndexedFile], copiesOutside: [String: Int], index: FileIndex,
                             label: String) throws -> (batch: String, trashed: Int, notSafe: [String]) {
        let byPath = Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let batch = UUID().uuidString
        try index.db.execute("INSERT OR REPLACE INTO batches (batch, label, at) VALUES (?,?,?)", [batch, label, Date()])
        var trashed = 0
        var notSafe: [String] = []
        for item in items where item.isDriveFile {
            guard let f = byPath[item.id], !f.sha256.isEmpty, (copiesOutside[f.sha256] ?? 0) >= 2,
                  (try? Fingerprint.sha256(of: f.url)) == f.sha256 else { notSafe.append(item.id); continue }
            var result: NSURL?
            try FileManager.default.trashItem(at: f.url, resultingItemURL: &result)
            guard let to = (result as URL?)?.path else { continue }
            try index.db.execute("INSERT INTO moves (batch, from_path, to_path, at, status) VALUES (?,?,?,?, 'done')", [batch, f.path, to, Date()])
            try index.remove(path: f.path)
            trashed += 1
        }
        return (batch, trashed, notSafe)
    }
}
