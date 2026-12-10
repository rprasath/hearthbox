import Foundation

public enum DuplicateKind: String, Sendable, CaseIterable {
    /// Byte-for-byte identical files.
    case exact
    /// The same photo saved at a different size or quality (e.g. a WhatsApp copy).
    case sameImage
}

public struct DuplicateGroup: Identifiable, Hashable, Sendable {
    public var id: String { keep.path }
    public var kind: DuplicateKind
    /// The copy the app recommends keeping.
    public var keep: IndexedFile
    /// The other copies, which would go to the Review folder.
    public var extras: [IndexedFile]
    public var all: [IndexedFile] { [keep] + extras }
    public var reclaimableBytes: Int64 { extras.reduce(0) { $0 + $1.size } }
}

/// Finds duplicate photos. Exact copies share a fingerprint; look-alike copies have
/// perceptual hashes within a few bits of each other.
public struct DuplicateFinder: Sendable {
    /// Max differing bits (out of 64) for two photos to count as the same image.
    public var maxHashDistance: Int

    public init(maxHashDistance: Int = 6) { self.maxHashDistance = maxHashDistance }

    /// Only photos that have a fingerprint take part; ones still in the background queue
    /// (empty `sha256`) are left out until they are fingerprinted.
    /// `context` is every indexed file (photos and videos), used to see Live Photo pairs; defaults to `photos`.
    public func findGroups(in photos: [IndexedFile], context: [IndexedFile]? = nil) -> [DuplicateGroup] {
        // Files only in iCloud have no fingerprint here: they are counted on screen, never compared.
        let photos = photos.filter { !$0.sha256.isEmpty && !$0.inCloud }
        // The RAW of a RAW+JPEG pair is the same picture as its JPEG, not a duplicate of it: only
        // each pair's primary takes part in the look-alike step (the pair moves as one anyway).
        let companions = AssetGroups.companionPaths(in: photos)
        let grouped = AssetGroups.groupedPaths(in: context ?? photos)
        // 1. Exact copies: same SHA-256.
        var groups: [DuplicateGroup] = []
        var representative: [IndexedFile] = []
        for (_, files) in Dictionary(grouping: photos, by: \.sha256) {
            var ranked = Self.rank(files)
            // A copy that is part of a pair (or has edits beside it) is the one to keep: parking it
            // would take its RAW or Live Photo movie along.
            if let i = ranked.firstIndex(where: { grouped.contains($0.path) }), i > 0 { ranked.insert(ranked.remove(at: i), at: 0) }
            if !companions.contains(ranked[0].path) { representative.append(ranked[0]) }
            if ranked.count > 1 {
                groups.append(DuplicateGroup(kind: .exact, keep: ranked[0], extras: Array(ranked.dropFirst())))
            }
        }

        // 2. Same image, different files: each group is built around the copy it keeps, and every
        // other member is within `maxHashDistance` of that copy (look-alikes are not chained).
        let hashed = Self.rank(representative.filter { $0.perceptualHash != nil && $0.perceptualHash != 0 && $0.perceptualHash != UInt64.max })
        let clusters = Self.cluster(hashed.map { $0.perceptualHash! }, maxDistance: maxHashDistance)
        for members in clusters where members.count > 1 {
            let files = members.map { hashed[$0] }
            // Merge any exact-copy extras of these files into the same group.
            var extras = Array(files.dropFirst())
            for f in files {
                if let i = groups.firstIndex(where: { $0.kind == .exact && $0.keep.path == f.path }) {
                    extras.append(contentsOf: groups[i].extras)
                    groups.remove(at: i)
                }
            }
            groups.append(DuplicateGroup(kind: .sameImage, keep: files[0], extras: extras))
        }
        return groups.sorted { $0.keep.bestDate > $1.keep.bestDate }
    }

    /// Orders copies best first: most pixels, then has a real capture date, then original
    /// camera formats, then biggest file, then shortest path.
    public static func rank(_ files: [IndexedFile]) -> [IndexedFile] {
        files.sorted { a, b in
            if a.pixelCount != b.pixelCount { return a.pixelCount > b.pixelCount }
            if (a.captured != nil) != (b.captured != nil) { return a.captured != nil }
            let fa = formatScore(a), fb = formatScore(b)
            if fa != fb { return fa > fb }
            if a.size != b.size { return a.size > b.size }
            if looksLikeMessagingCopy(a) != looksLikeMessagingCopy(b) { return !looksLikeMessagingCopy(a) }
            return a.path.count < b.path.count
        }
    }

    static func formatScore(_ f: IndexedFile) -> Int {
        switch f.url.pathExtension.lowercased() {
        case "dng", "cr2", "cr3", "nef", "arw", "orf", "rw2", "raf", "srw", "pef": return 3
        case "heic", "heif", "tif", "tiff", "png": return 2
        case "jpg", "jpeg": return 1
        default: return 0
        }
    }

    static func looksLikeMessagingCopy(_ f: IndexedFile) -> Bool {
        let n = f.name.uppercased()
        return n.contains("-WA") || n.contains("WHATSAPP") || n.hasPrefix("SIGNAL-") || n.hasPrefix("TELEGRAM")
    }

    /// Groups hashes within `maxDistance` bits of each group's first member. `hashes` must be in
    /// keep order (best first): each hash not yet taken starts a group and takes every untaken hash
    /// within `maxDistance` of it, so A~B and B~C never put A and C together unless A~C too.
    /// Leftovers start their own groups. Each group lists its starting hash first.
    /// Uses band indexing so it stays fast for 100k+ photos: two hashes within d bits must match
    /// exactly in at least one of d+1 bands (pigeonhole), so only those pairs are compared.
    static func cluster(_ hashes: [UInt64], maxDistance: Int) -> [[Int]] {
        let bands = maxDistance + 1
        let bitsPerBand = 64 / bands
        var neighbours = [[Int]](repeating: [], count: hashes.count)
        for b in 0..<bands {
            let shift = UInt64(b * bitsPerBand)
            let width = b == bands - 1 ? 64 - b * bitsPerBand : bitsPerBand
            let mask: UInt64 = width >= 64 ? .max : (UInt64(1) << UInt64(width)) - 1
            var buckets: [UInt64: [Int]] = [:]
            for (i, h) in hashes.enumerated() { buckets[(h >> shift) & mask, default: []].append(i) }
            for (_, members) in buckets where members.count > 1 {
                // Large buckets mean a near-blank band (e.g. flat sky); cap the work.
                let capped = members.prefix(400)
                for i in capped.indices {
                    for j in capped.index(after: i)..<capped.endIndex {
                        let a = capped[i], c = capped[j]
                        if PerceptualHash.distance(hashes[a], hashes[c]) <= maxDistance {
                            neighbours[a].append(c)
                            neighbours[c].append(a)
                        }
                    }
                }
            }
        }
        var taken = [Bool](repeating: false, count: hashes.count)
        var out: [[Int]] = []
        for i in hashes.indices where !taken[i] {
            taken[i] = true
            var group = [i]
            for j in Set(neighbours[i]).sorted() where !taken[j] {
                taken[j] = true
                group.append(j)
            }
            out.append(group)
        }
        return out
    }

    /// Moves planned for parking the extra copies in the Review folder.
    public static func reviewMoves(for groups: [DuplicateGroup], reviewRoot: String) -> [PlannedMove] {
        var taken = Set<String>()
        var moves: [PlannedMove] = []
        for g in groups {
            for e in g.extras {
                let dest = FileMover.freePath((reviewRoot as NSString).appendingPathComponent("\(ReviewShelf.duplicates)/\(e.relativePath)"), taken: taken)
                taken.insert(dest)
                moves.append(PlannedMove(from: e.path, to: dest))
            }
        }
        return moves
    }
}
