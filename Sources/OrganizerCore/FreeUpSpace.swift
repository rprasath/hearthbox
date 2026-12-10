import Foundation

/// The three groups on the Free up space screen.
public enum FreeUpKind: String, CaseIterable, Sendable {
    case withoutFamily, utility, largeVideos

    public var title: String {
        switch self {
        case .withoutFamily: return "Photos without family"
        case .utility: return "Screenshots and utility photos"
        case .largeVideos: return "Large videos"
        }
    }

    public var explanation: String {
        switch self {
        case .withoutFamily: return "Every face is someone you haven't marked as family. Photos with no faces are never included."
        case .utility: return "Screenshots, receipts, whiteboards and photos of documents."
        case .largeVideos: return "Videos over 500 MB, biggest first."
        }
    }
}

public struct FreeUpGroup: Sendable {
    public let kind: FreeUpKind
    public let files: [IndexedFile]
    public init(kind: FreeUpKind, files: [IndexedFile]) { self.kind = kind; self.files = files }
    public var bytes: Int64 { files.reduce(0) { $0 + $1.size } }
}

public enum FreeUpSpace {
    public static let largeVideoBytes: Int64 = 500 * 1_000_000

    /// Photos with at least one face, where no face belongs to a family group. A photo with a face
    /// the analyzer hasn't grouped yet is left out (we can't tell who it is).
    public static func withoutFamily(_ photos: [IndexedFile], faces: [DetectedFace], groups: [FaceGroup],
                                     marks: FamilyMarks) -> [IndexedFile] {
        var groupOfFace: [String: FaceGroup] = [:]
        for g in groups { for f in g.faces { groupOfFace[f.faceID] = g } }
        let facesByPhoto = Dictionary(grouping: faces, by: \.path)
        return photos.filter { p in
            guard let fs = facesByPhoto[p.path], !fs.isEmpty else { return false }
            return fs.allSatisfy { f in
                guard let g = groupOfFace[f.faceID] else { return false }
                return !marks.isFamily(g)
            }
        }
        .sorted { $0.bestDate > $1.bestDate }
    }

    /// Screenshots (by name) and photos Apple's analyzer calls utility (receipts, documents…).
    public static func utility(_ photos: [IndexedFile], utilityPaths: Set<String>) -> [IndexedFile] {
        photos.filter { CleanupScanner.isScreenshot($0.name) || utilityPaths.contains($0.path) }
            .sorted { $0.size > $1.size }
    }

    public static func largeVideos(_ videos: [IndexedFile], over limit: Int64 = largeVideoBytes) -> [IndexedFile] {
        videos.filter { $0.kind == .video && $0.size > limit }.sorted { $0.size > $1.size }
    }

    /// The unknown people in a set of photos, for the "Mark more people as family" list: unnamed,
    /// non-family groups with the number of those photos they appear in, most first.
    public static func unknownPeople(in photos: [IndexedFile], groups: [FaceGroup], marks: FamilyMarks) -> [(group: FaceGroup, photos: Int)] {
        let paths = Set(photos.map(\.path))
        return groups.filter { !marks.isFamily($0) }
            .map { g in (g, Set(g.faces.map(\.path)).intersection(paths).count) }
            .filter { $0.1 > 0 }
            .sorted { $0.1 > $1.1 }
    }
}

public enum ReviewMoves {
    /// Moves that park files in `<review>/<folder>/` (never deleted; undo brings them back).
    public static func plan(_ files: [IndexedFile], reviewRoot: String, folder: String) -> [PlannedMove] {
        var taken = Set<String>()
        return files.map { f in
            let target = (reviewRoot as NSString).appendingPathComponent("\(folder)/\(f.name)")
            let dest = FileMover.freePath(target, taken: taken)
            taken.insert(dest)
            return PlannedMove(from: f.path, to: dest)
        }
    }
}
