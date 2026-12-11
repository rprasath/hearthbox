import Foundation

// MARK: Schema version 9

extension FileIndex {
    /// Version 9: folders kept whole instead of scanned (code projects, app libraries, virtual machines).
    func migrateToVersion9() throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS scan_units (
                path TEXT PRIMARY KEY, root TEXT NOT NULL, kind TEXT NOT NULL, label TEXT NOT NULL,
                size INTEGER NOT NULL DEFAULT 0, size_capped INTEGER NOT NULL DEFAULT 0, seen REAL NOT NULL)
            """)
    }
}

/// A folder Hearthbox keeps whole rather than looking inside: a code project, an app's library or
/// a virtual machine. Nothing in it is indexed, organized or shown with photos and documents.
public struct ScanUnit: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable, CaseIterable { case code, appLibrary, virtualMachine }
    public var id: String { path }
    public let path: String
    public let root: String
    public let kind: Kind
    /// ".NET", "JavaScript", "Lightroom", "Parallels"…
    public let label: String
    public var size: Int64
    /// The size is at least this (the walk stopped early in a very large folder).
    public var sizeCapped: Bool
    public var name: String { (path as NSString).lastPathComponent }

    public init(path: String, root: String, kind: Kind, label: String, size: Int64 = 0, sizeCapped: Bool = false) {
        self.path = path; self.root = root; self.kind = kind; self.label = label; self.size = size; self.sizeCapped = sizeCapped
    }
}

public enum ScanUnits {
    /// Files (exact names) that make a folder a code project, with the kind they mean.
    static let markerNames: [String: String] = [
        "package.json": "JavaScript", "Package.swift": "Apple (Swift)", "pom.xml": "Java", "build.gradle": "Java",
        "build.gradle.kts": "Java", "Cargo.toml": "Rust", "go.mod": "Go", "pyproject.toml": "Python", "setup.py": "Python",
        "CMakeLists.txt": "C/C++", "Gemfile": "Ruby", "composer.json": "PHP", ".git": "Git",
    ]
    /// Files or folders (by extension) that make a folder a code project.
    static let markerExtensions: [String: String] = [
        "sln": ".NET", "csproj": ".NET", "vbproj": ".NET", "fsproj": ".NET", "xcodeproj": "Apple (Xcode)", "xcworkspace": "Apple (Xcode)",
    ]
    /// Folders (by extension) that are an app's library: skipped inside, listed as one item.
    static let appLibraries: [String: String] = [
        "photoslibrary": "Photos", "musiclibrary": "Music", "tvlibrary": "TV", "lrdata": "Lightroom", "imovielibrary": "iMovie",
        "fcpbundle": "Final Cut Pro", "logicx": "Logic Pro", "band": "GarageBand", "aplibrary": "Aperture",
    ]
    /// Virtual machines and containers: skipped (back them up only if you choose to).
    static let virtualMachines: [String: String] = ["pvm": "Parallels", "vmwarevm": "VMware", "utm": "UTM", "vbox": "VirtualBox"]
    /// Build output and dependency folders: never backed up, even with code projects included.
    public static let buildFolders: Set<String> = ["bin", "obj", "build", "dist", "target", "node_modules", ".build", "DerivedData",
                                                   "Pods", ".venv", "venv", "__pycache__", ".gradle", ".next", ".nuxt", "vendor"]

    /// What `name` (a folder's last component) and its contents make it, if anything.
    public static func classify(name: String, contents: [String]) -> (ScanUnit.Kind, String)? {
        let ext = (name as NSString).pathExtension.lowercased()
        if let l = appLibraries[ext] { return (.appLibrary, l) }
        if let l = virtualMachines[ext] { return (.virtualMachine, l) }
        // The most specific marker wins (a .NET solution with a .git folder is .NET).
        var found: String?
        for c in contents {
            if let l = markerExtensions[(c as NSString).pathExtension.lowercased()] { return (.code, l) }
            if let l = markerNames[c], found == nil || found == "Git" { found = l }
        }
        return found.map { (.code, $0) }
    }

    /// Looks at a folder on disk. Nil for an ordinary folder.
    public static func detect(_ path: String) -> (ScanUnit.Kind, String)? {
        let name = (path as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension.lowercased()
        if appLibraries[ext] != nil || virtualMachines[ext] != nil { return classify(name: name, contents: []) }
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
        return classify(name: name, contents: contents)
    }

    /// Size of a folder, stopping after `limit` items (then `capped` is true).
    public static func size(of path: String, limit: Int = 20_000) -> (bytes: Int64, capped: Bool) {
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey],
                                                     options: [], errorHandler: { _, _ in true }) else { return (0, false) }
        var total: Int64 = 0
        var n = 0
        for case let u as URL in e {
            n += 1
            if n > limit { return (total, true) }
            let v = try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            total += Int64(v?.totalFileAllocatedSize ?? v?.fileSize ?? 0)
        }
        return (total, false)
    }

    public static func save(_ u: ScanUnit, index: FileIndex, at: Date = Date()) throws {
        try index.db.execute("""
            INSERT OR REPLACE INTO scan_units (path, root, kind, label, size, size_capped, seen) VALUES (?,?,?,?,?,?,?)
            """, [u.path, u.root, u.kind.rawValue, u.label, u.size, u.sizeCapped ? 1 : 0, at])
    }

    public static func all(index: FileIndex) throws -> [ScanUnit] {
        try index.db.query("SELECT * FROM scan_units ORDER BY kind, path").compactMap { r in
            guard let p = r.string("path"), let k = ScanUnit.Kind(rawValue: r.string("kind") ?? "") else { return nil }
            return ScanUnit(path: p, root: r.string("root") ?? "", kind: k, label: r.string("label") ?? "",
                            size: r.int("size") ?? 0, sizeCapped: (r.int("size_capped") ?? 0) != 0)
        }
    }

    /// Units of `root` not seen since `before` (deleted or no longer a project) are forgotten.
    static func removeUnseen(root: String, under: String? = nil, before: Date, index: FileIndex) throws {
        if let under {
            try index.db.execute("DELETE FROM scan_units WHERE root=? AND (path=? OR substr(path,1,?)=?) AND seen < ?",
                                 [root, under, under.unicodeScalars.count + 1, under + "/", before])
        } else {
            try index.db.execute("DELETE FROM scan_units WHERE root=? AND seen < ?", [root, before])
        }
    }

    /// Files indexed by older versions inside what is now a code project, app library or VM:
    /// taken out of the index (the files themselves are not touched) and the folders listed as units.
    /// `explicit` folders (ones you chose) are never treated this way. Returns files removed and units.
    @discardableResult
    public static func cleanUpIndex(_ index: FileIndex, explicit: Set<String>, detect: (String) -> (ScanUnit.Kind, String)? = ScanUnits.detect)
        throws -> (files: Int, units: [ScanUnit]) {
        var verdict: [String: (ScanUnit.Kind, String)?] = [:]
        var found: [String: (root: String, kind: ScanUnit.Kind, label: String)] = [:]
        for r in try index.db.query("SELECT path, root FROM files") {
            guard let p = r.string("path"), let root = r.string("root"), p.hasPrefix(root + "/") else { continue }
            var folder = root
            for part in p.dropFirst(root.count + 1).split(separator: "/").dropLast() {
                folder += "/" + part
                if explicit.contains(folder) { continue }
                if verdict[folder] == nil { verdict[folder] = .some(detect(folder)) }
                if let hit = verdict[folder] ?? nil {
                    found[folder] = (root, hit.0, hit.1)
                    break
                }
            }
        }
        var removed = 0
        var units: [ScanUnit] = []
        // Outermost units only.
        let outer = found.keys.sorted().reduce(into: [String]()) { acc, p in if !acc.contains(where: { p.hasPrefix($0 + "/") }) { acc.append(p) } }
        for p in outer {
            removed += try index.removeTree(p)
            let f = found[p]!
            let s = size(of: p)
            let u = ScanUnit(path: p, root: f.root, kind: f.kind, label: f.label, size: s.bytes, sizeCapped: s.capped)
            try save(u, index: index)
            units.append(u)
        }
        return (removed, units)
    }
}
