import Foundation

/// One library: measure what is unique across this Mac, iCloud Drive and each drive, copy one best
/// copy of everything into the library (copy, never move), and mark old folders "Safe to clear" once
/// their files have two verified copies. Nothing is cleared automatically.
public enum OneLibrary {
    /// Where a file lives, for measuring: the library, this Mac, iCloud Drive or a drive.
    public struct Place: Hashable, Sendable, Identifiable, Comparable {
        public enum Kind: Int, Sendable { case library, mac, iCloud, drive }
        public var id: String { key }
        public let key: String
        public let name: String
        public let kind: Kind
        public static func < (a: Place, b: Place) -> Bool { (a.kind.rawValue, a.name) < (b.kind.rawValue, b.name) }
    }

    public static func place(of path: String, libraryRoot: String?, home: String, volumes: String = "/Volumes") -> Place {
        place(of: path, libraryRoots: libraryRoot.map { [$0] } ?? [], home: home, volumes: volumes)
    }

    /// The library is its bases (Documents, Photos, Videos), wherever each one is.
    public static func place(of path: String, libraryRoots: [String], home: String, volumes: String = "/Volumes") -> Place {
        if libraryRoots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return Place(key: "library", name: "Library", kind: .library) }
        if path.hasPrefix(home + "/Library/Mobile Documents/") { return Place(key: "icloud", name: "iCloud Drive", kind: .iCloud) }
        if path.hasPrefix(volumes + "/") {
            let name = path.dropFirst(volumes.count + 1).split(separator: "/").first.map(String.init) ?? "Drive"
            return Place(key: "drive:" + name, name: name, kind: .drive)
        }
        return Place(key: "mac", name: "This Mac", kind: .mac)
    }

    public struct PlaceMeasure: Equatable, Sendable, Identifiable {
        public var id: String { place.key }
        public let place: Place
        public var files = 0
        public var bytes: Int64 = 0
        /// Content found nowhere else.
        public var uniqueFiles = 0
        public var uniqueBytes: Int64 = 0
        /// Content that also exists in another place.
        public var copyBytes: Int64 { bytes - uniqueBytes }
        /// Content here that is not in the library yet.
        public var toCopyFiles = 0
        public var toCopyBytes: Int64 = 0
    }

    public struct Measure: Equatable, Sendable {
        public var places: [PlaceMeasure] = []
        /// All distinct content, counted once.
        public var uniqueFiles = 0
        public var uniqueBytes: Int64 = 0
        /// Distinct content not in the library yet (what "Copy to the library" would add).
        public var toCopyFiles = 0
        public var toCopyBytes: Int64 = 0
        public var libraryFree: Int64 = 0
        public var poolUsable: Int64 = 0
        /// GB short: library space for what is to copy; pool space for one more copy of everything.
        public var libraryShortBytes: Int64 { max(0, toCopyBytes - libraryFree) }
        public var poolShortBytes: Int64 { max(0, uniqueBytes - poolUsable) }
        public var fits: Bool { libraryShortBytes == 0 && poolShortBytes == 0 }
    }

    /// Measures by fingerprint. Files without one yet are counted as unique to their place.
    public static func measure(_ files: [IndexedFile], libraryRoot: String?, home: String,
                               libraryFree: Int64, poolUsable: Int64, volumes: String = "/Volumes") -> Measure {
        measure(files, libraryRoots: libraryRoot.map { [$0] } ?? [], home: home, libraryFree: libraryFree, poolUsable: poolUsable, volumes: volumes)
    }

    public static func measure(_ files: [IndexedFile], libraryRoots: [String], home: String,
                               libraryFree: Int64, poolUsable: Int64, volumes: String = "/Volumes") -> Measure {
        var m = Measure(libraryFree: libraryFree, poolUsable: poolUsable)
        var placesBySha: [String: Set<String>] = [:]
        var sizeBySha: [String: Int64] = [:]
        var placeOf: [String: Place] = [:]
        for f in files where !f.sha256.isEmpty {
            let p = place(of: f.path, libraryRoots: libraryRoots, home: home, volumes: volumes)
            placeOf[f.path] = p
            placesBySha[f.sha256, default: []].insert(p.key)
            sizeBySha[f.sha256] = f.size
        }
        var byPlace: [String: PlaceMeasure] = [:]
        for f in files {
            let p = placeOf[f.path] ?? place(of: f.path, libraryRoots: libraryRoots, home: home, volumes: volumes)
            var pm = byPlace[p.key] ?? PlaceMeasure(place: p)
            pm.files += 1
            pm.bytes += f.size
            if f.sha256.isEmpty || (placesBySha[f.sha256]?.count ?? 1) == 1 { pm.uniqueFiles += 1; pm.uniqueBytes += f.size }
            byPlace[p.key] = pm
        }
        m.uniqueFiles = sizeBySha.count + files.filter { $0.sha256.isEmpty }.count
        m.uniqueBytes = sizeBySha.values.reduce(0, +) + files.filter { $0.sha256.isEmpty }.reduce(0) { $0 + $1.size }
        for (sha, places) in placesBySha where !places.contains("library") {
            m.toCopyFiles += 1
            m.toCopyBytes += sizeBySha[sha] ?? 0
            for k in places { byPlace[k]?.toCopyFiles += 1; byPlace[k]?.toCopyBytes += sizeBySha[sha] ?? 0 }
        }
        m.places = byPlace.values.sorted { $0.place < $1.place }
        return m
    }

    // MARK: Copy to the library

    public struct PlannedCopy: Hashable, Sendable, Identifiable {
        public var id: String { to }
        public let from: String
        public let to: String
        /// Empty for a companion file (an edit sidecar or a Live Photo's video), copied with its photo.
        public let sha: String
        /// Already on the drive the library folder is on: moved (renamed) there, not copied. Takes no space.
        public var move = false
    }

    /// True when two paths are on the same volume (so a move is a rename and takes no space).
    /// Asked of the nearest folder that exists; answers are remembered per folder.
    public final class VolumeMatcher: @unchecked Sendable {
        private var ids: [String: String] = [:]
        private let lock = NSLock()
        public init() {}
        public func id(_ path: String) -> String? {
            let dir = LibraryBases.existingAncestor((path as NSString).deletingLastPathComponent)
            if let c = lock.withLock({ ids[dir] }) { return c }
            guard let v = try? URL(fileURLWithPath: dir).resourceValues(forKeys: [.volumeIdentifierKey]),
                  let id = v.volumeIdentifier.map({ "\($0)" }) else { return nil }
            lock.withLock { ids[dir] = id }
            return id
        }
        public func same(_ a: String, _ b: String) -> Bool {
            guard let x = id(a), let y = id(b) else { return false }
            return x == y
        }
    }

    /// One best copy of each piece of content that is not in the library yet: full resolution, real
    /// date, original format, not a messaging-app copy. Photos and videos go in by year (or event),
    /// documents by person and topic. `only` limits it to one place (a drive in the migration wizard).
    public static func plan(_ files: [IndexedFile], libraryRoot: String, photoRoot: String, documentRoot: String,
                            videoRoot: String? = nil, libraryRoots: [String]? = nil, layout: PhotoLayout, eventGapHours: Double = 8, analyses: [String: (topic: String, person: String?)] = [:],
                            home: String, only placeKey: String? = nil, volumes: String = "/Volumes",
                            listDirectory: (String) -> [String] = AssetGroups.diskListing,
                            sameVolume: ((String, String) -> Bool)? = nil, keepNamedFolders: Bool = false) -> [PlannedCopy] {
        let libraryRoots = libraryRoots ?? [libraryRoot]
        let inLibrary = Set(files.filter { place(of: $0.path, libraryRoots: libraryRoots, home: home, volumes: volumes).kind == .library }.map(\.sha256))
        let candidates = files.filter { !$0.sha256.isEmpty && !$0.inCloud && !inLibrary.contains($0.sha256)
            && place(of: $0.path, libraryRoots: libraryRoots, home: home, volumes: volumes).kind != .library }
        var best: [IndexedFile] = []
        for (_, group) in Dictionary(grouping: candidates, by: \.sha256) {
            // In the wizard, only content that lives on that drive (its best copy may still be elsewhere).
            if let k = placeKey, !group.contains(where: { place(of: $0.path, libraryRoots: libraryRoots, home: home, volumes: volumes).key == k }) { continue }
            // Content already on the drive its library folder is on is moved there (no space
            // needed); otherwise the best copy is copied.
            let ranked = DuplicateFinder.rank(group)
            if let sameVolume, let local = ranked.first(where: { f in
                sameVolume(f.path, f.kind == .document ? documentRoot : (f.kind == .video ? (videoRoot ?? photoRoot) : photoRoot))
            }) {
                best.append(local)
            } else if let b = ranked.first { best.append(b) }
        }
        var out: [PlannedCopy] = []
        var taken = Set<String>()
        var media = best.filter { $0.kind == .photo || $0.kind == .video }
        var docs = best.filter { $0.kind == .document }
        // Named folders ("Goa trip", "Wedding/Reception") stay whole, as albums; only loose files
        // and camera dumps (DCIM, Untitled, date folders) are sorted by date.
        if keepNamedFolders {
            for f in media + docs {
                guard let album = albumFolder(of: f) else { continue }
                let base = f.kind == .document ? documentRoot : (f.kind == .video ? (videoRoot ?? photoRoot) : photoRoot)
                let rel = String(f.path.dropFirst(album.path.count + 1))
                let dest = FileMover.freePath(base + "/" + album.name + "/" + rel, taken: taken)
                taken.insert(dest)
                out.append(PlannedCopy(from: f.path, to: dest, sha: f.sha256))
            }
            let inAlbums = Set(out.map(\.from))
            media.removeAll { inAlbums.contains($0.path) }
            docs.removeAll { inAlbums.contains($0.path) }
        }
        for mv in PhotoOrganizer.plan(media, layout: layout, libraryRoot: photoRoot, videoRoot: videoRoot) {
            let dest = FileMover.freePath(mv.to, taken: taken)
            taken.insert(dest)
            let sha = media.first { $0.path == mv.from }?.sha256 ?? ""
            out.append(PlannedCopy(from: mv.from, to: dest, sha: sha))
        }
        // Media already at its planned place cannot be (it is outside the library), so every one has a move.
        for d in docs {
            let a = analyses[d.path]
            var folder = documentRoot
            if let person = a?.person, !person.isEmpty { folder += "/" + FileNames.sanitizeFolder(person) }
            folder += "/" + FileNames.sanitizeFolder(a?.topic ?? "Unsorted")
            let dest = FileMover.freePath(folder + "/" + d.name, taken: taken)
            taken.insert(dest)
            out.append(PlannedCopy(from: d.path, to: dest, sha: d.sha256))
        }
        // Companions (edit sidecars, Live Photo videos, RAW+JPEG pairs) go with their photo.
        let moves = out.map { PlannedMove(from: $0.from, to: $0.to) }
        let expanded = AssetGroups.expand(moves, listDirectory: listDirectory)
        let planned = Set(out.map(\.from))
        for mv in expanded where !planned.contains(mv.from) {
            let dest = FileMover.freePath(mv.to, taken: taken)
            taken.insert(dest)
            out.append(PlannedCopy(from: mv.from, to: dest, sha: ""))
        }
        if let sameVolume { for i in out.indices { out[i].move = sameVolume(out[i].from, out[i].to) } }
        return out.sorted { $0.to < $1.to }
    }

    public struct CopyReport: Equatable, Sendable {
        public var batch = ""
        public var copied = 0
        public var bytes: Int64 = 0
        public var failed: [String] = []
        public var copiedPaths: [String] = []
        /// Set when copying stopped because a drive was full: "Photos SSD is full. …".
        public var stopped: String?
    }

    /// Copies into the library: each to a temporary name, checked against its fingerprint, then
    /// renamed into place. Journaled (op 'copy'): Undo puts the copies in the Trash; the originals are untouched.
    public static func copy(_ plan: [PlannedCopy], index: FileIndex, label: String,
                            progress: ((Int, Int) -> Void)? = nil, isCancelled: () -> Bool = { false },
                            free: (String) -> Int64? = DiskSpace.free) throws -> CopyReport {
        var rep = CopyReport(batch: UUID().uuidString)
        let fm = FileManager.default
        try index.db.execute("INSERT OR REPLACE INTO batches (batch, label, at) VALUES (?,?,?)", [rep.batch, label, Date()])
        for (i, c) in plan.enumerated() {
            if isCancelled() { break }
            progress?(i + 1, plan.count)
            guard fm.fileExists(atPath: c.from), !fm.fileExists(atPath: c.to) else { rep.failed.append(c.from); continue }
            // Room for this file plus a margin on the library drive; otherwise stop, nothing half-written.
            let size = Int64((try? fm.attributesOfItem(atPath: c.from)[.size] as? NSNumber)??.int64Value ?? 0)
            if let f = free(c.to), f < size + DiskSpace.minimumFree {
                rep.stopped = DiskSpace.fullMessage(c.to)
                break
            }
            try index.db.execute("INSERT INTO moves (batch, from_path, to_path, at, status, op) VALUES (?,?,?,?, 'pending', 'copy')",
                                 [rep.batch, c.from, c.to, Date()])
            do {
                try fm.createDirectory(atPath: (c.to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                let tmp = c.to + ".organizer-partial"
                try? fm.removeItem(atPath: tmp)
                try fm.copyItem(atPath: c.from, toPath: tmp)
                if !c.sha.isEmpty, try Fingerprint.sha256(of: URL(fileURLWithPath: tmp)) != c.sha {
                    try? fm.removeItem(atPath: tmp)
                    throw CocoaError(.fileWriteUnknown)
                }
                try fm.moveItem(atPath: tmp, toPath: c.to)
                try index.db.execute("UPDATE moves SET status='done' WHERE batch=? AND to_path=? AND status='pending'", [rep.batch, c.to])
                rep.copied += 1
                rep.bytes += Int64((try? fm.attributesOfItem(atPath: c.to)[.size] as? NSNumber)??.int64Value ?? 0)
                rep.copiedPaths.append(c.to)
            } catch {
                try? fm.removeItem(atPath: c.to + ".organizer-partial")
                try index.db.execute("DELETE FROM moves WHERE batch=? AND to_path=? AND status='pending'", [rep.batch, c.to])
                if isDiskFullError(error) {
                    rep.stopped = DiskSpace.fullMessage(c.to)
                    break
                }
                rep.failed.append(c.from)
            }
        }
        return rep
    }

    // MARK: Safe to clear

    public struct ClearCandidate: Hashable, Sendable, Identifiable {
        public var id: String { folder }
        public let folder: String
        public let files: [String]
        public let bytes: Int64
    }

    /// Folders outside the library whose every tracked file is in the library and has at least two
    /// verified copies on separate drives besides the folder itself (`copies` per content: the library
    /// copy plus checked pool copies, see `copiesOutside`). The largest
    /// such folders are listed (not each subfolder). Only tracked files are cleared; anything else in
    /// the folder stays where it is.
    public static func safeToClear(_ files: [IndexedFile], copies: [String: Int], libraryRoot: String, home: String,
                                   only placeKey: String? = nil, volumes: String = "/Volumes") -> [ClearCandidate] {
        safeToClear(files, copies: copies, libraryRoots: [libraryRoot], home: home, only: placeKey, volumes: volumes)
    }

    /// `keep`: files that are themselves counted as backup copies (adopted on a pool drive): a folder
    /// holding one is never offered, or clearing it would remove the copy it relies on.
    public static func safeToClear(_ files: [IndexedFile], copies: [String: Int], libraryRoots: [String], home: String,
                                   only placeKey: String? = nil, volumes: String = "/Volumes", keep: Set<String> = [],
                                   minCopies: Int = 2) -> [ClearCandidate] {
        func inLib(_ p: String) -> Bool { libraryRoots.contains { p.hasPrefix($0 + "/") } }
        let inLibrary = Set(files.filter { inLib($0.path) }.map(\.sha256))
        let outside = files.filter { !inLib($0.path) && !$0.path.contains("/\(ReviewFolder.name)/") }
            .filter { placeKey == nil || place(of: $0.path, libraryRoots: libraryRoots, home: home, volumes: volumes).key == placeKey }
        func safe(_ f: IndexedFile) -> Bool {
            !f.sha256.isEmpty && !keep.contains(f.path) && inLibrary.contains(f.sha256) && (copies[f.sha256] ?? 0) >= minCopies
        }
        // Folder → all safe? A folder holding a library base is never offered.
        let protected = Set(libraryRoots.flatMap { r -> [String] in
            var out: [String] = [], d = r
            while d.count > 1 { out.append(d); d = (d as NSString).deletingLastPathComponent }
            return out
        })
        var allSafe: [String: Bool] = [:]
        var filesIn: [String: [IndexedFile]] = [:]
        for f in outside {
            var dir = (f.path as NSString).deletingLastPathComponent
            // The scanned folder itself counts (a whole old drive), but never the home folder.
            while dir.count >= f.root.count, dir != home, dir.count > 1 {
                allSafe[dir] = (allSafe[dir] ?? true) && safe(f)
                filesIn[dir, default: []].append(f)
                dir = (dir as NSString).deletingLastPathComponent
            }
        }
        let safeDirs = allSafe.filter(\.value).map(\.key).sorted()
        var out: [ClearCandidate] = []
        for d in safeDirs where !protected.contains(d) && !safeDirs.contains(where: { d.hasPrefix($0 + "/") && !protected.contains($0) }) {
            let fs = filesIn[d] ?? []
            out.append(ClearCandidate(folder: d, files: fs.map(\.path), bytes: fs.reduce(0) { $0 + $1.size }))
        }
        return out.sorted { $0.bytes > $1.bytes }
    }

    /// Library copy (1) plus checked pool copies, per content.
    public static func copiesOutside(poolCopies: [String: Int], files: [IndexedFile], libraryRoot: String) -> [String: Int] {
        copiesOutside(poolCopies: poolCopies, files: files, libraryRoots: [libraryRoot])
    }

    public static func copiesOutside(poolCopies: [String: Int], files: [IndexedFile], libraryRoots: [String]) -> [String: Int] {
        var out: [String: Int] = [:]
        for f in files where libraryRoots.contains(where: { f.path.hasPrefix($0 + "/") }) && !f.sha256.isEmpty {
            out[f.sha256] = 1 + (poolCopies[f.sha256] ?? 0)
        }
        return out
    }

    /// Moves to Review (kept 30 days, then Trash per the Review setting) for the chosen folders.
    public static func clearMoves(_ candidates: [ClearCandidate], reviewRoot: String) -> [PlannedMove] {
        var taken = Set<String>()
        var out: [PlannedMove] = []
        for c in candidates {
            let base = (reviewRoot as NSString).appendingPathComponent("In the library/" + (c.folder as NSString).lastPathComponent)
            for f in c.files {
                let rel = String(f.dropFirst(c.folder.count + 1))
                let dest = FileMover.freePath((base as NSString).appendingPathComponent(rel), taken: taken)
                taken.insert(dest)
                out.append(PlannedMove(from: f, to: dest))
            }
        }
        return out
    }

    /// The nearest folder above a file (below the folder it was found in) with a name of its own:
    /// "Goa trip" for ".../Goa trip/DCIM/IMG_1.jpg". Nil for loose files and camera dumps.
    public static func albumFolder(of f: IndexedFile) -> (path: String, name: String)? {
        var dir = (f.path as NSString).deletingLastPathComponent
        while dir.count > f.root.count, dir.hasPrefix(f.root + "/") {
            let name = (dir as NSString).lastPathComponent
            if !FolderPairs.isGenericFolder(name) && !ReviewFolder.names.contains(name) { return (dir, name) }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return nil
    }
}
