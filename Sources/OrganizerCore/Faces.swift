import CoreGraphics
import Foundation

/// A face the analyzer found. `bounds` is normalised with (0,0) at the top left of the photo.
public struct DetectedFace: Hashable, Sendable {
    public var faceID: String
    /// Photo path (we use the path as the analyzer's asset id).
    public var path: String
    /// The analyzer's current group; nil until it has clustered.
    public var entityID: String?
    public var bounds: CGRect

    public init(faceID: String, path: String, entityID: String?, bounds: CGRect) {
        self.faceID = faceID
        self.path = path
        self.entityID = entityID
        self.bounds = bounds
    }
}

/// What the app needs from a face-grouping engine. Apple's FaceGroupAnalyzer (macOS 27+) is the
/// real one; tests use a fake.
public protocol FaceGrouping: Sendable {
    /// Detects faces in the photos and stores them in the engine. Returns the faces per photo path.
    func addPhotos(_ photos: [(path: String, url: URL)]) async throws -> [String: [DetectedFace]]
    func removePhotos(_ paths: [String]) async throws
    /// Clusters faces into groups (entities). Cheap when nothing changed.
    func cluster() async throws
    /// Every stored face with its current group.
    func allFaces() async throws -> [DetectedFace]
}

/// A group of faces shown on the People screen: either a named person (which can span several
/// of the analyzer's groups after a merge) or one unnamed analyzer group.
public struct FaceGroup: Identifiable, Hashable, Sendable {
    /// "p<personID>" for named groups, "e<entityID>" for unnamed ones.
    public var id: String
    public var personID: Int64?
    public var entityIDs: [String]
    public var faces: [DetectedFace]
    public var photoPaths: [String] { Array(Set(faces.map(\.path))).sorted() }
}

/// Face results kept in our database. Names and corrections are stored per face (face ids
/// are stable), so they survive the analyzer re-clustering and changing its group ids.
public struct FaceStore: Sendable {
    public let index: FileIndex
    public init(index: FileIndex) { self.index = index }

    var db: SQLiteDatabase { index.db }

    // MARK: Queue (photos to send to the analyzer)

    /// Fingerprinted photos not yet sent to the analyzer, or changed since.
    public func photosNeedingFaces(limit: Int) throws -> [IndexedFile] {
        try db.query("""
            SELECT f.* FROM files f LEFT JOIN face_scans s ON s.path = f.path
            WHERE f.kind = 'photo' AND f.cloud = 0 AND \(ProcessOnce.notExtra) AND f.fingerprinted IS NOT NULL AND f.sha256 != ''
              AND (s.path IS NULL OR s.modified != f.modified)
            ORDER BY f.path LIMIT ?
            """, [limit]).map(FileIndex.decode)
    }

    public func pendingCount() throws -> Int {
        Int(try db.query("""
            SELECT COUNT(*) AS n FROM files f LEFT JOIN face_scans s ON s.path = f.path
            WHERE f.kind = 'photo' AND f.cloud = 0 AND \(ProcessOnce.notExtra) AND f.fingerprinted IS NOT NULL AND f.sha256 != ''
              AND (s.path IS NULL OR s.modified != f.modified)
            """).first?.int("n") ?? 0)
    }

    public func scannedCount() throws -> Int {
        Int(try db.query("SELECT COUNT(*) AS n FROM face_scans").first?.int("n") ?? 0)
    }

    /// Records the faces found in a batch of photos (replacing older results for those photos).
    public func record(_ facesByPath: [String: [DetectedFace]], scanned: [IndexedFile]) throws {
        try db.transaction {
            for f in scanned {
                try db.execute("DELETE FROM faces WHERE path=?", [f.path])
                for face in facesByPath[f.path] ?? [] { try insert(face) }
                try db.execute("INSERT OR REPLACE INTO face_scans (path, modified, at) VALUES (?,?,?)", [f.path, f.modified, Date()])
            }
        }
    }

    private func insert(_ face: DetectedFace) throws {
        try db.execute("INSERT OR REPLACE INTO faces (face_id, path, entity_id, x, y, w, h) VALUES (?,?,?,?,?,?,?)",
                       [face.faceID, face.path, face.entityID, Double(face.bounds.minX), Double(face.bounds.minY),
                        Double(face.bounds.width), Double(face.bounds.height)])
    }

    /// After clustering: stores every face's current group.
    public func replaceAll(_ faces: [DetectedFace]) throws {
        try db.transaction {
            try db.execute("DELETE FROM faces")
            for f in faces { try insert(f) }
        }
    }

    public func needsClustering() throws -> Bool {
        (try db.query("SELECT 1 AS x FROM faces WHERE entity_id IS NULL LIMIT 1").first) != nil
    }

    public func faces() throws -> [DetectedFace] {
        try db.query("SELECT * FROM faces").map { r in
            DetectedFace(faceID: r.string("face_id") ?? "", path: r.string("path") ?? "", entityID: r.string("entity_id"),
                         bounds: CGRect(x: r.double("x") ?? 0, y: r.double("y") ?? 0, width: r.double("w") ?? 0, height: r.double("h") ?? 0))
        }
    }

    // MARK: Names, merges and corrections

    public func assignments() throws -> [String: Int64] {
        var out: [String: Int64] = [:]
        for r in try db.query("SELECT face_id, person_id FROM face_people") {
            if let f = r.string("face_id"), let p = r.int("person_id") { out[f] = p }
        }
        return out
    }

    public func exclusions() throws -> Set<String> {
        Set(try db.query("SELECT face_id FROM face_exclusions").compactMap { $0.string("face_id") })
    }

    /// Names a group: all its faces now belong to `personID`. Naming a second group with the same
    /// person merges them.
    public func assign(_ group: FaceGroup, to personID: Int64) throws {
        try db.transaction {
            for f in group.faces {
                try db.execute("INSERT OR REPLACE INTO face_people (face_id, person_id) VALUES (?,?)", [f.faceID, personID])
            }
        }
    }

    /// Merges `other` into `target` (which must be named, or gets named `personID`).
    public func merge(_ other: FaceGroup, into target: FaceGroup, personID: Int64) throws {
        try assign(target, to: personID)
        try assign(other, to: personID)
    }

    /// "Not this person": the face is left out of every named group from now on.
    public func exclude(faceID: String) throws {
        try db.transaction {
            try db.execute("DELETE FROM face_people WHERE face_id=?", [faceID])
            try db.execute("INSERT OR REPLACE INTO face_exclusions (face_id) VALUES (?)", [faceID])
        }
    }

    /// Forgets the name of a group (its faces become unnamed again).
    public func unname(personID: Int64) throws {
        try db.execute("DELETE FROM face_people WHERE person_id=?", [personID])
    }

    public func groups() throws -> [FaceGroup] {
        FaceGroups.resolve(faces: try faces(), assignments: try assignments(), exclusions: try exclusions())
    }

    /// Photo path -> names of the people in it.
    public func peopleByPhoto(names: [Int64: String]) throws -> [String: [String]] {
        var out: [String: Set<String>] = [:]
        for g in try groups() {
            guard let p = g.personID, let n = names[p] else { continue }
            for path in g.photoPaths { out[path, default: []].insert(n) }
        }
        return out.mapValues { $0.sorted() }
    }
}

public enum FaceGroups {
    /// Turns stored faces into groups. A face named by the user keeps its person. An analyzer
    /// group whose named faces mostly (over half) belong to one person is that person's group, so
    /// new faces the analyzer adds to it get the name too. Excluded faces never join a named group.
    public static func resolve(faces: [DetectedFace], assignments: [String: Int64], exclusions: Set<String>) -> [FaceGroup] {
        let byEntity = Dictionary(grouping: faces.filter { $0.entityID != nil }, by: { $0.entityID! })
        var entityPerson: [String: Int64] = [:]
        for (entity, members) in byEntity {
            let named = members.compactMap { assignments[$0.faceID] }
            guard !named.isEmpty else { continue }
            let counts = Dictionary(grouping: named, by: { $0 }).mapValues(\.count)
            if let (person, n) = counts.max(by: { $0.value < $1.value }), Double(n) * 2 > Double(named.count) {
                entityPerson[entity] = person
            }
        }

        var named: [Int64: (entities: Set<String>, faces: [DetectedFace])] = [:]
        var unnamed: [String: [DetectedFace]] = [:]
        for f in faces {
            if exclusions.contains(f.faceID) {
                if let e = f.entityID, entityPerson[e] == nil { unnamed[e, default: []].append(f) }
                continue
            }
            if let p = assignments[f.faceID] ?? f.entityID.flatMap({ entityPerson[$0] }) {
                named[p, default: ([], [])].faces.append(f)
                if let e = f.entityID { named[p]!.entities.insert(e) }
            } else if let e = f.entityID {
                unnamed[e, default: []].append(f)
            }
        }
        var out = named.map { FaceGroup(id: "p\($0.key)", personID: $0.key, entityIDs: $0.value.entities.sorted(), faces: $0.value.faces) }
        out += unnamed.map { FaceGroup(id: "e\($0.key)", personID: nil, entityIDs: [$0.key], faces: $0.value) }
        // Named first, then by number of photos.
        return out.sorted {
            if ($0.personID != nil) != ($1.personID != nil) { return $0.personID != nil }
            if $0.photoPaths.count != $1.photoPaths.count { return $0.photoPaths.count > $1.photoPaths.count }
            return $0.id < $1.id
        }
    }
}

/// Phase 2c of the background queue: sends photos to the face engine in batches, then clusters.
public struct FaceScanner: Sendable {
    public let store: FaceStore
    public let engine: any FaceGrouping
    public init(store: FaceStore, engine: any FaceGrouping) {
        self.store = store
        self.engine = engine
    }

    /// Adds up to `limit` queued photos; when none are left, clusters once and stores the groups.
    /// Returns how many photos (or 1 for a clustering pass) were processed; 0 means nothing to do.
    public func step(limit: Int) async throws -> Int {
        let batch = try store.photosNeedingFaces(limit: limit)
        if !batch.isEmpty {
            let existing = batch.filter { FileManager.default.fileExists(atPath: $0.path) && !store.index.skipIfInCloud($0) }
            let found = try await engine.addPhotos(existing.map { ($0.path, $0.url) })
            try store.record(found, scanned: batch)
            return batch.count
        }
        if try store.needsClustering() {
            try await engine.cluster()
            try store.replaceAll(try await engine.allFaces())
            return 1
        }
        return 0
    }
}

#if canImport(MediaIntelligence) && !NO_APPLE_INTELLIGENCE
import MediaIntelligence

/// Apple's on-device face grouping (macOS 27+). Its data lives in `<app data>/Faces`.
@available(macOS 27.0, *)
public final class AppleFaceGrouping: FaceGrouping {
    let analyzer: FaceGroupAnalyzer

    public init(workingDirectory: URL) throws {
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        analyzer = try FaceGroupAnalyzer(workingDirectory: workingDirectory)
    }

    public func addPhotos(_ photos: [(path: String, url: URL)]) async throws -> [String: [DetectedFace]] {
        let assets = photos.map { MediaIntelligenceImageAsset(id: .init($0.path), kind: .url($0.url)) }
        var out: [String: [DetectedFace]] = [:]
        for p in photos { out[p.path] = [] }
        guard !assets.isEmpty else { return out }
        for try await (assetID, faces) in try await analyzer.insertOrUpdateAssets(assets) {
            out[assetID.rawValue] = faces.map(Self.convert)
        }
        return out
    }

    public func removePhotos(_ paths: [String]) async throws {
        try await analyzer.deleteAssets(paths.map { .init($0) })
    }

    public func cluster() async throws {
        try await analyzer.update()
    }

    public func allFaces() async throws -> [DetectedFace] {
        var out: [DetectedFace] = []
        for try await f in analyzer.allFaces { out.append(Self.convert(f)) }
        return out
    }

    static func convert(_ f: FaceGroupAnalyzer.Face) -> DetectedFace {
        DetectedFace(faceID: f.id.rawValue, path: f.assetID.rawValue, entityID: f.entityID?.rawValue, bounds: f.bounds)
    }
}
#endif

public enum FaceEngines {
    /// The system face engine when this Mac has it (macOS 27+), else nil and the People screen
    /// explains why it is not available.
    public static func system(dataDirectory: URL) -> (any FaceGrouping)? {
        #if canImport(MediaIntelligence) && !NO_APPLE_INTELLIGENCE
        if #available(macOS 27.0, *) {
            return try? AppleFaceGrouping(workingDirectory: dataDirectory.appendingPathComponent("Faces", isDirectory: true))
        }
        #endif
        return nil
    }

    /// A small square image of one face, cropped from a photo (for the People grid).
    public static func faceThumbnail(_ face: DetectedFace, maxPixel: Int = 256) -> CGImage? {
        guard let image = PhotoMetadata.thumbnail(of: URL(fileURLWithPath: face.path), maxPixel: 1024) else { return nil }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        // Normalised, top-left origin; CGImage cropping also uses top-left. Add some margin.
        let b = face.bounds
        let side = max(b.width * w, b.height * h) * 1.6
        let cx = b.midX * w, cy = b.midY * h
        let rect = CGRect(x: cx - side / 2, y: cy - side / 2, width: side, height: side)
            .intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
        guard !rect.isEmpty else { return nil }
        return image.cropping(to: rect)
    }
}
