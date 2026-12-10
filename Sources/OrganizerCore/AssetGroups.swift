import Foundation

/// Files that belong together and must travel together: a Live Photo (IMG_1.HEIC + IMG_1.MOV),
/// a RAW+JPEG pair (DSC_1.NEF + DSC_1.JPG) and their sidecars (IMG_1.AAE edits, DSC_1.xmp or
/// DSC_1.NEF.xmp). They share a folder and a name; only the extension differs. Moving or renaming
/// one without the others breaks the Live Photo, loses the RAW, or orphans the edits.
public enum AssetGroups {
    public enum Role: Int, Comparable, Sendable {
        // Lower is more important: the primary is the member with the lowest role.
        case rendered = 0, raw, live, sidecar
        public static func < (a: Role, b: Role) -> Bool { a.rawValue < b.rawValue }
    }

    static let rendered: Set<String> = ["heic", "heif", "jpg", "jpeg"]
    static let raw: Set<String> = ["dng", "cr2", "cr3", "nef", "arw", "orf", "rw2", "raf", "srw", "pef"]
    static let sidecars: Set<String> = ["aae", "xmp"]

    /// What part a file can play in a group, from its name; nil if it never joins one.
    public static func role(of name: String) -> Role? {
        let ext = (name as NSString).pathExtension.lowercased()
        if rendered.contains(ext) { return .rendered }
        if raw.contains(ext) { return .raw }
        if ext == "mov" { return .live }
        if sidecars.contains(ext) { return .sidecar }
        return nil
    }

    /// The shared name: "IMG_1" for IMG_1.HEIC, IMG_1.MOV, IMG_1.AAE and IMG_1.HEIC.xmp. Case is ignored.
    public static func stem(of name: String) -> String {
        var stem = (name as NSString).deletingPathExtension
        if sidecars.contains((name as NSString).pathExtension.lowercased()),
           role(of: stem).map({ $0 == .rendered || $0 == .raw }) == true {
            stem = (stem as NSString).deletingPathExtension
        }
        return stem
    }

    /// Folder + lowercased stem: files with the same key may form a group.
    public static func key(of path: String) -> String? {
        let name = (path as NSString).lastPathComponent
        guard role(of: name) != nil else { return nil }
        return (path as NSString).deletingLastPathComponent + "/" + stem(of: name).lowercased()
    }

    /// Whether these same-key files really are one asset: at least one image, plus a different
    /// kind of companion (a RAW next to a JPEG/HEIC, a Live Photo movie, or a sidecar).
    /// Two plain images with the same name (IMG_1.JPG and IMG_1.HEIC) are not grouped.
    public static func formsGroup(_ names: [String]) -> Bool {
        let roles = names.compactMap(role(of:))
        let hasRendered = roles.contains(.rendered), hasRaw = roles.contains(.raw)
        guard hasRendered || hasRaw else { return false }
        return (hasRendered && hasRaw) || roles.contains(.live) || roles.contains(.sidecar)
    }

    /// The member whose place and name the others follow: the JPEG/HEIC, else the RAW.
    public static func primary(of paths: [String]) -> String? {
        paths.min { a, b in
            let ra = role(of: (a as NSString).lastPathComponent) ?? .sidecar
            let rb = role(of: (b as NSString).lastPathComponent) ?? .sidecar
            if ra != rb { return ra < rb }
            return a < b
        }
    }

    /// Among indexed files, the members of a group that are not its primary (the RAW of a RAW+JPEG
    /// pair, for example). Duplicate finding leaves these out so the pair is never called a duplicate.
    public static func companionPaths(in files: [IndexedFile]) -> Set<String> {
        var byKey: [String: [String]] = [:]
        for f in files { if let k = key(of: f.path) { byKey[k, default: []].append(f.path) } }
        var out = Set<String>()
        for (_, paths) in byKey where paths.count > 1 {
            guard formsGroup(paths.map { ($0 as NSString).lastPathComponent }), let p = primary(of: paths) else { continue }
            for q in paths where q != p { out.insert(q) }
        }
        return out
    }

    /// Every indexed file that is part of a group (primary or companion).
    public static func groupedPaths(in files: [IndexedFile]) -> Set<String> {
        var byKey: [String: [String]] = [:]
        for f in files { if let k = key(of: f.path) { byKey[k, default: []].append(f.path) } }
        var out = Set<String>()
        for (_, paths) in byKey where paths.count > 1 && formsGroup(paths.map { ($0 as NSString).lastPathComponent }) {
            out.formUnion(paths)
        }
        return out
    }

    /// Paths of every file in a group with `path` (itself included), found on disk.
    public static func members(of path: String, listDirectory: (String) -> [String] = diskListing) -> [String] {
        guard let k = key(of: path) else { return [path] }
        let dir = (path as NSString).deletingLastPathComponent
        let same = listDirectory(dir).filter { key(of: dir + "/" + $0) == k }
        guard same.count > 1, formsGroup(same) else { return [path] }
        return same.map { dir + "/" + $0 }.sorted()
    }

    public static let diskListing: (String) -> [String] = { dir in
        (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
    }

    /// Makes every plan keep groups together. Each group follows its primary: the companions go to
    /// the primary's new folder under the primary's new name (only the extension differs), choosing
    /// "name (2)" for all of them if any one name is taken. If the primary is not moving, its
    /// companions stay with it too. Companions not in the plan (sidecars, the Live Photo movie) are
    /// added. Moves that keep a file where it is (tags only) are left as they are.
    public static func expand(_ moves: [PlannedMove], listDirectory: (String) -> [String] = diskListing,
                              exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [PlannedMove] {
        var cache: [String: [String]] = [:]
        let list: (String) -> [String] = { dir in
            if let c = cache[dir] { return c }
            let l = listDirectory(dir)
            cache[dir] = l
            return l
        }
        // Find the groups the plan touches.
        var groupOf: [String: [String]] = [:]   // member path -> all members
        for m in moves where m.isMove && groupOf[m.from] == nil {
            let members = members(of: m.from, listDirectory: list)
            guard members.count > 1 else { continue }
            for p in members { groupOf[p] = members }
        }
        guard !groupOf.isEmpty else { return moves }

        let moveOf = Dictionary(moves.map { ($0.from, $0) }, uniquingKeysWith: { a, _ in a })
        var taken = Set(moves.filter { groupOf[$0.from] == nil }.map(\.to))
        var out: [PlannedMove] = []
        var done = Set<String>()
        for m in moves {
            guard let members = groupOf[m.from] else { out.append(m); continue }
            guard let primary = primary(of: members), done.insert(primary).inserted else { continue }
            // The primary is not moving: the whole group stays where it is.
            guard let pm = moveOf[primary], pm.isMove else {
                for p in members where p != primary { if let own = moveOf[p], !own.isMove { out.append(own) } }
                if let own = moveOf[primary] { out.append(own) }
                continue
            }
            let destDir = (pm.to as NSString).deletingLastPathComponent
            let destStem = stem(of: (pm.to as NSString).lastPathComponent)
            let fromStem = stem(of: (primary as NSString).lastPathComponent)
            func dests(_ stem: String) -> [(String, String)] {
                members.map { p in
                    // The primary keeps the extension its plan gave it (".heic" after a rename by date).
                    let name = p == primary ? (pm.to as NSString).lastPathComponent : (p as NSString).lastPathComponent
                    let skip = p == primary ? destStem.count : fromStem.count
                    let tail = String(name.dropFirst(min(skip, name.count)))  // ".MOV", ".CR2.xmp"
                    return (p, (destDir as NSString).appendingPathComponent(stem + tail))
                }
            }
            var plan = dests(destStem)
            var n = 2
            while plan.contains(where: { taken.contains($0.1) || ($0.1 != $0.0 && exists($0.1)) }) {
                plan = dests("\(destStem) (\(n))")
                n += 1
            }
            for (from, to) in plan {
                taken.insert(to)
                let tags = moveOf[from]?.addTags ?? pm.addTags
                if from != to || !tags.isEmpty { out.append(PlannedMove(from: from, to: to, addTags: tags)) }
            }
        }
        return out
    }
}
