import Foundation

/// Guided setup, step 4: duplicates grouped by the two folders they sit in ("Old Drive/Photos 2019"
/// and "Pictures/2019"), each with a suggested keeper. Accepting a pair parks the extras in Review
/// (on their own drive, so nothing is copied), or leaves them where they are as a backup copy when
/// they are on another physical drive than the keeper. Nothing is deleted.
public enum FolderPairs {
    public enum Fate: String, Sendable, Equatable {
        /// Same drive as the keeper: moved to Review (kept 30 days).
        case park
        /// Another physical drive: left in place and counted as a backup copy.
        case backupCopy
    }

    public enum Match: String, Sendable, Equatable {
        case exact      // same fingerprint (SHA-256)
        case lookAlike  // same picture at another size or format
        case cloudName  // only in iCloud: same name and size as a file here (not downloaded)
    }

    public struct Extra: Hashable, Sendable, Identifiable {
        public var id: String { file.path }
        public let file: IndexedFile
        public let keep: IndexedFile
        public let fate: Fate
        public let match: Match
    }

    public struct Pair: Hashable, Sendable, Identifiable {
        public var id: String { keepFolder + "\u{1}" + extraFolder }
        /// The folder the keepers are in, and the one with the extra copies.
        public let keepFolder: String
        public let extraFolder: String
        public var extras: [Extra]
        public var bytes: Int64 { extras.reduce(0) { $0 + $1.file.size } }
        public var parkCount: Int { extras.filter { $0.fate == .park }.count }
        public var backupCount: Int { extras.filter { $0.fate == .backupCopy }.count }
    }

    /// Folder names cameras and phones make up: a photo in a named folder ("Goa trip") is kept
    /// over the same photo in one of these.
    static let genericFolder = try! NSRegularExpression(
        pattern: #"^(dcim|\d{3}[a-z_]{5}|\d{3}apple|camera( roll)?|untitled( folder)?( \d+)?|new folder( \d+)?|import(ed)?|photos?|pictures|downloads?|desktop|misc|backup|copy|export(s|ed)?|\d{4}([-_.]\d{2}([-_.]\d{2})?)?)$"#,
        options: [.caseInsensitive])

    static func isGenericFolder(_ name: String) -> Bool {
        genericFolder.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }

    /// "IMG_1234 (1).jpg", "IMG_1234 copy.jpg", "photo-edited.jpg", "Exported Photos/…".
    static func looksLikeCopyOrEdit(_ f: IndexedFile) -> Bool {
        let n = (f.name as NSString).deletingPathExtension.lowercased()
        let dir = ((f.path as NSString).deletingLastPathComponent as NSString).lastPathComponent.lowercased()
        return n.hasSuffix(" copy") || n.range(of: #" copy \d+$|\(\d+\)$|-\d$|[-_ ](edited|export(ed)?|modified)$"#, options: .regularExpression) != nil
            || dir.contains("export") || DuplicateFinder.looksLikeMessagingCopy(f)
    }

    /// The keeper rule: (1) already in the library, (2) in a named folder rather than DCIM or
    /// Untitled, (3) the original over an edit, export or copy, then the larger file, (4) on this
    /// Mac or the library's drive over an old drive, (5) the oldest.
    public static func keeper(_ group: [IndexedFile], libraryRoots: [String], isPreferredDrive: (String) -> Bool) -> IndexedFile? {
        func inLib(_ f: IndexedFile) -> Bool { libraryRoots.contains { f.path.hasPrefix($0 + "/") } }
        func named(_ f: IndexedFile) -> Bool {
            !isGenericFolder(((f.path as NSString).deletingLastPathComponent as NSString).lastPathComponent)
        }
        return group.filter { !$0.inCloud }.min { a, b in
            if inLib(a) != inLib(b) { return inLib(a) }
            if named(a) != named(b) { return named(a) }
            let ca = looksLikeCopyOrEdit(a), cb = looksLikeCopyOrEdit(b)
            if ca != cb { return !ca }
            if a.pixelCount != b.pixelCount { return a.pixelCount > b.pixelCount }
            if a.size != b.size { return a.size > b.size }
            let pa = isPreferredDrive(a.path), pb = isPreferredDrive(b.path)
            if pa != pb { return pa }
            if a.bestDate != b.bestDate { return a.bestDate < b.bestDate }
            return a.path < b.path
        } ?? group.first
    }

    /// Every set of copies, grouped by (keeper's folder, extra's folder), biggest pair first.
    /// `physical` names the physical drive a path is on; `isPreferredDrive` is this Mac or the
    /// library's drive. Files already in Review are left out.
    public static func pairs(_ files: [IndexedFile], libraryRoots: [String], lookAlikes: Bool = true,
                             physical: (String) -> String, isPreferredDrive: (String) -> Bool) -> [Pair] {
        let live = files.filter { !$0.path.contains("/\(ReviewFolder.name)/") && !$0.path.contains("/\(ReviewFolder.legacyName)/") }
        var sets: [([IndexedFile], Match)] = []
        var exactExtras = Set<String>()
        // Exact copies.
        let local = live.filter { !$0.sha256.isEmpty && !$0.inCloud }
        for (_, g) in Dictionary(grouping: local, by: \.sha256) where g.count > 1 {
            sets.append((g, .exact))
            if let k = keeper(g, libraryRoots: libraryRoots, isPreferredDrive: isPreferredDrive) {
                for f in g where f.path != k.path { exactExtras.insert(f.path) }
            }
        }
        // iCloud-only files: same name and size as a local file.
        let byNameSize = Dictionary(grouping: local, by: { "\($0.name.lowercased())|\($0.size)" })
        for c in live where c.inCloud {
            if let g = byNameSize["\(c.name.lowercased())|\(c.size)"], let k = keeper(g, libraryRoots: libraryRoots, isPreferredDrive: isPreferredDrive) {
                sets.append(([k, c], .cloudName))
            }
        }
        // Look-alikes: the same picture at another size or format.
        if lookAlikes {
            let photos = local.filter { $0.kind == .photo && $0.perceptualHash != nil }
            // One per content (exact copies are handled above), compared by picture.
            for g in DuplicateFinder().findGroups(in: photos) where g.kind == .sameImage {
                var seen = Set<String>()
                let members = g.all.filter { !exactExtras.contains($0.path) && seen.insert($0.sha256).inserted }
                guard members.count > 1 else { continue }
                sets.append((members, .lookAlike))
            }
        }
        var out: [String: Pair] = [:]
        for (g, match) in sets {
            guard let k = match == .lookAlike ? DuplicateFinder.rank(g).first : keeper(g, libraryRoots: libraryRoots, isPreferredDrive: isPreferredDrive) else { continue }
            let kf = (k.path as NSString).deletingLastPathComponent
            for e in g where e.path != k.path {
                let ef = (e.path as NSString).deletingLastPathComponent
                let fate: Fate = physical(e.path) == physical(k.path) || e.inCloud ? .park : .backupCopy
                let id = kf + "\u{1}" + ef
                out[id, default: Pair(keepFolder: kf, extraFolder: ef, extras: [])].extras.append(Extra(file: e, keep: k, fate: fate, match: match))
            }
        }
        return out.values.map { p in
            var p = p
            p.extras.sort { $0.file.path < $1.file.path }
            return p
        }.sorted { ($0.extras.count, $0.id) > ($1.extras.count, $1.id) }
    }

    /// Where an extra is parked: a Review folder on its own drive, so parking never copies.
    /// `mainReview` is the Review folder by the library (used for this Mac's own disk).
    public static func parkRoot(for path: String, mainReview: String, volumes: String = "/Volumes") -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        let vparts = volumes.split(separator: "/", omittingEmptySubsequences: true)
        if parts.count > vparts.count + 1, Array(parts.prefix(vparts.count)) == vparts {
            let volumeRoot = "/" + parts.prefix(vparts.count + 1).joined(separator: "/")
            if !mainReview.hasPrefix(volumeRoot + "/") { return volumeRoot + "/" + ReviewFolder.name }
        }
        return mainReview
    }

    /// The moves that park the accepted pairs' extras (only those whose fate is `.park`).
    public static func parkMoves(_ pairs: [Pair], mainReview: String, volumes: String = "/Volumes") -> [PlannedMove] {
        var taken = Set<String>()
        var out: [PlannedMove] = []
        for p in pairs {
            for e in p.extras where e.fate == .park {
                let root = parkRoot(for: e.file.path, mainReview: mainReview, volumes: volumes)
                let dest = FileMover.freePath((root as NSString).appendingPathComponent("\(ReviewShelf.duplicates)/\(e.file.relativePath)"), taken: taken)
                taken.insert(dest)
                out.append(PlannedMove(from: e.file.path, to: dest))
            }
        }
        return out
    }
}

/// Guided setup steps 2 and 3: per chosen folder, how many files of each kind, how big, and how many
/// have their fingerprint. One query, so it is cheap to ask often.
public struct FolderProgress: Equatable, Sendable, Identifiable {
    public var id: String { root }
    public let root: String
    public var files = 0
    public var bytes: Int64 = 0
    public var photos = 0
    public var videos = 0
    public var documents = 0
    public var fingerprinted = 0
    /// Only in iCloud: matched by name and size, never downloaded, so never "to fingerprint".
    public var inCloud = 0
    public var toFingerprint: Int { max(0, files - fingerprinted - inCloud) }
    public var fingerprintDone: Bool { toFingerprint == 0 }
    public var fingerprintFraction: Double { files == 0 ? 1 : Double(fingerprinted + inCloud) / Double(files) }

    public init(root: String) { self.root = root }

    public static func all(_ index: FileIndex) throws -> [String: FolderProgress] {
        var out: [String: FolderProgress] = [:]
        let rows = try index.db.query("""
            SELECT root, kind, COUNT(*) AS n, SUM(size) AS bytes,
                   SUM(CASE WHEN sha256 != '' THEN 1 ELSE 0 END) AS done,
                   SUM(CASE WHEN cloud = 1 AND sha256 = '' THEN 1 ELSE 0 END) AS cloud
            FROM files GROUP BY root, kind
            """)
        for r in rows {
            guard let root = r.string("root") else { continue }
            var p = out[root] ?? FolderProgress(root: root)
            let n = Int(r.int("n") ?? 0)
            p.files += n
            p.bytes += r.int("bytes") ?? 0
            p.fingerprinted += Int(r.int("done") ?? 0)
            p.inCloud += Int(r.int("cloud") ?? 0)
            switch FileKind(rawValue: r.string("kind") ?? "") {
            case .photo: p.photos += n
            case .video: p.videos += n
            case .document: p.documents += n
            default: break
            }
            out[root] = p
        }
        return out
    }
}
